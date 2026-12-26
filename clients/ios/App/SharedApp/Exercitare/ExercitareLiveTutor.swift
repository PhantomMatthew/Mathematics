import ExercitareClientCore
import SwiftUI

enum ExercitareLearningFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}

extension ExercitareStore {
    func learningRequest(_ path: String, _ method: String = "GET", _ body: [String: JSONValue]? = nil) async throws -> JSONValue {
        let generation = learningGeneration
        do {
            let value = try await performLearningRequest(path, method, body)
            guard generation == learningGeneration else { throw CancellationError() }
            return value
        } catch {
            guard generation == learningGeneration else { throw CancellationError() }
            throw error
        }
    }

    private func performLearningRequest(_ path: String, _ method: String, _ body: [String: JSONValue]?) async throws -> JSONValue {
        if let learningRequestOverride {
            return try await learningRequestOverride(path, method, body)
        }
        guard let notebook = env?.notebook, let scope = await notebook.notebookScope() else {
            throw ExercitareLearningFailure.message("在线服务尚未连接，请联网重试")
        }
        return try await notebook.scopedNotebookRequest(path: path, method: method, body: body.map(JSONValue.object), scope: scope)
    }

    func learningToast(_ prefix: String, _ error: Error) {
        if error is CancellationError { return }
        toast("\(prefix)：\(error.localizedDescription)")
    }

    /// 清掉只属于当前账号的在线学习状态，避免带到下一个账号
    func resetLiveLearningState() {
        learningGeneration += 1
        liveTutorLoaded = false
        liveSessionIDs = []
        tutorModelOptions = []
        tutorModelOptionsLoaded = false
        tutorModelOptionsLoading = false
        tutorModelLoadFailed = false
        tutorDrafts = [:]
        clearTutorPreview()
        assessmentPreview = nil
        learningRequestIDs = [:]
    }

    func clearTutorPreview() {
        tutorPreview = nil
        tutorPreviewSessionID = nil
        tutorPreviewQuestion = ""
        tutorPreviewRouteID = ""
        tutorPreviewReveal = false
    }

    func stableLearningRequestID(_ key: String) -> String {
        if let id = learningRequestIDs[key] { return id }
        if learningRequestIDs.count >= 100, let first = learningRequestIDs.keys.first {
            learningRequestIDs.removeValue(forKey: first)
        }
        let id = UUID().uuidString.lowercased()
        learningRequestIDs[key] = id
        return id
    }

    func assistedSource(_ link: ExercitareLink) throws -> JSONValue {
        guard link.kind == .mistake, UUID(uuidString: link.id) != nil,
              let info = sourceInfo(link), !info.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExercitareLearningFailure.message("真实辅导当前仅支持已同步的本人错题来源")
        }
        let original = liveOriginals[link.id]?.content
        let authorizedText = original?.stemText ?? original?.stemLatex ?? info.excerpt
        return .object([
            "kind": .string("mistake"),
            "id": .string(link.id),
            "text": .string(String(authorizedText.prefix(4000))),
        ])
    }

    private func learningLink(_ value: JSONValue) -> ExercitareLink? {
        guard let id = value["id"]?.stringValue else { return nil }
        switch value.familyText("kind") {
        case "mistake": return ExercitareLink(kind: .mistake, id: id)
        case "lesson": return ExercitareLink(kind: .section, id: id)
        case "work": return ExercitareLink(kind: .note, id: id)
        case "paper": return ExercitareLink(kind: .file, id: id)
        default: return nil
        }
    }

    private func mappedTutorSession(_ value: JSONValue) -> ExercitareSession {
        let sources = value["sources"]?.familyRows.compactMap(learningLink) ?? []
        let rows = value["messages"]?.familyRows ?? []
        let messages = rows.compactMap { row -> ExercitareMessage? in
            guard let text = row["text"]?.stringValue else { return nil }
            let role: ExercitareMessage.Role = row.familyText("role") == "user" ? .user : .assistant
            let provenance = row["provenance"]
            return ExercitareMessage(
                role: role,
                text: text,
                cites: row["citations"]?.familyRows.compactMap(learningLink) ?? sources,
                uncertainty: row["uncertainty"]?.stringValue,
                provider: provenance?["provider"]?.stringValue,
                model: provenance?["model"]?.stringValue
            )
        }
        let firstQuestion = messages.first(where: { $0.role == .user })?.text
        var session = ExercitareSession(
            id: value.familyText("id"),
            title: firstQuestion.map { String($0.prefix(18)) } ?? "新对话",
            sources: sources,
            messages: messages,
            routeID: value.familyText("route_id")
        )
        if let lastUser = rows.last(where: { $0.familyText("role") == "user" }) {
            session.reveal = lastUser["reveal_answer"] == .bool(true)
        }
        return session
    }

    func applyTutorSession(_ value: JSONValue) {
        let mapped = mappedTutorSession(value)
        liveSessionIDs.insert(mapped.id)
        if let index = sessions.firstIndex(where: { $0.id == mapped.id }) {
            var updated = mapped
            updated.busy = sessions[index].busy
            updated.context = sessions[index].context
            updated.stage = sessions[index].stage
            updated.reveal = sessions[index].reveal
            if sessions[index].title != "新对话", mapped.title == "新对话" {
                updated.title = sessions[index].title
            }
            sessions[index] = updated
        } else {
            sessions.insert(mapped, at: 0)
        }
        if !sessions.contains(where: { $0.id == tutorSession }), let first = sessions.first {
            tutorSession = first.id
        }
    }

    func ensureLiveTutorSession(_ sid: String) async throws {
        if liveSessionIDs.contains(sid) { return }
        guard let session = session(sid) else { throw ExercitareLearningFailure.message("对话不存在") }
        let sources = try session.sources.map(assistedSource)
        guard !sources.isEmpty else { throw ExercitareLearningFailure.message("请先关联至少一道本人错题") }
        let value = try await learningRequest("/learning/tutor/sessions", "POST", [
            "id": .string(sid),
            "sources": .array(sources),
            "opt_in": .bool(true),
            "route_id": .string(session.routeID),
        ])
        applyTutorSession(value)
    }

    func liveLoadTutorModels() async {
        guard !tutorModelOptionsLoaded, !tutorModelOptionsLoading else { return }
        tutorModelOptionsLoading = true
        defer { tutorModelOptionsLoading = false }
        tutorModelLoadFailed = false
        do {
            try await fetchTutorModels()
        } catch {
            if !(error is CancellationError) { tutorModelLoadFailed = true }
            learningToast("模型列表加载失败", error)
        }
    }

    private func fetchTutorModels() async throws {
        let value = try await learningRequest("/learning/tutor/models")
        tutorModelOptions = value["items"]?.familyRows.compactMap { row in
            guard let id = row["route_id"]?.stringValue,
                  let label = row["label"]?.stringValue else { return nil }
            return ExercitareTutorModelOption(id: id, label: label,
                                      provider: row["provider"]?.stringValue ?? "",
                                      model: row["model"]?.stringValue ?? "")
        } ?? []
        tutorModelOptionsLoaded = true
        tutorModelLoadFailed = false
    }

    /// 保存过的模型可能已从服务端移除，使用前重新核对，不擅自换成别的模型
    private func ensureTutorRouteAvailable(_ routeID: String) async throws {
        guard !routeID.isEmpty else { return }
        try await fetchTutorModels()
        guard tutorModelOptions.contains(where: { $0.id == routeID }) else {
            throw ExercitareLearningFailure.message("所选模型已下线，请重新选择模型")
        }
    }

    func liveSelectTutorModel(_ routeID: String, sessionID sid: String, previous: String, previousLast: String) {
        Task {
            defer {
                if let index = sessions.firstIndex(where: { $0.id == sid }) {
                    sessions[index].busy = false
                }
            }
            do {
                let value = try await learningRequest("/learning/tutor/sessions/\(sid)/model", "PUT", [
                    "route_id": .string(routeID),
                ])
                applyTutorSession(value)
            } catch {
                if let index = sessions.firstIndex(where: { $0.id == sid }), sessions[index].routeID == routeID {
                    sessions[index].routeID = previous
                    if lastTutorRouteID == routeID {
                        lastTutorRouteID = previousLast
                        persistTutorModelPreference()
                    }
                }
                learningToast("模型切换失败", error)
            }
        }
    }

    func liveLoadTutorSessions() async {
        guard !liveTutorLoaded else { return }
        do {
            let value = try await learningRequest("/learning/tutor/sessions")
            let rows = value["items"]?.familyRows ?? []
            for row in rows.prefix(20) {
                let id = row.familyText("id")
                guard !id.isEmpty else { continue }
                applyTutorSession(try await learningRequest("/learning/tutor/sessions/\(id)"))
            }
            liveTutorLoaded = true
        } catch {
            learningToast("对话历史加载失败", error)
        }
    }

    func liveSendTutor(_ question: String, to sid: String, confirmed: Bool) {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let index = sessions.firstIndex(where: { $0.id == sid }), !sessions[index].busy else { return }
        // 等待网络期间对话可能被删除或清空，下面的任务只用这里取好的值，不再用 index
        let reveal = sessions[index].reveal
        let routeID = sessions[index].routeID
        if confirmed {
            guard tutorPreviewSessionID == sid, tutorPreviewQuestion == text,
                  tutorPreviewRouteID == routeID,
                  tutorPreviewReveal == reveal,
                  let token = tutorPreview?["preview_token"] else {
                toast("预览已变化，请重新预览后再发送")
                return
            }
            sessions[index].busy = true
            Task {
                defer {
                    if let current = sessions.firstIndex(where: { $0.id == sid }) {
                        sessions[current].busy = false
                    }
                }
                do {
                    let value = try await learningRequest("/learning/tutor/sessions/\(sid)/messages", "POST", [
                        "request_id": .string(stableLearningRequestID("tutor:\(token.pretty)")),
                        "message": .string(text),
                        "reveal_answer": .bool(reveal),
                        "preview_token": token,
                        "external_consent": .bool(true),
                    ])
                    guard session(sid) != nil else { return }
                    applyTutorSession(value)
                    clearTutorPreview()
                    clearTutorDraft(for: sid)
                } catch {
                    learningToast("发送失败", error)
                }
            }
            return
        }

        sessions[index].busy = true
        Task {
            defer {
                if let current = sessions.firstIndex(where: { $0.id == sid }) {
                    sessions[current].busy = false
                }
            }
            do {
                try await ensureTutorRouteAvailable(routeID)
                try await ensureLiveTutorSession(sid)
                let preview = try await learningRequest("/learning/tutor/sessions/\(sid)/preview", "POST", [
                    "message": .string(text),
                    "reveal_answer": .bool(reveal),
                ])
                guard session(sid) != nil else { return }
                tutorPreview = preview
                tutorPreviewSessionID = sid
                tutorPreviewQuestion = text
                tutorPreviewRouteID = routeID
                tutorPreviewReveal = reveal
                modal = .preview(question: text, session: sid)
            } catch {
                learningToast("无法生成发送预览", error)
            }
        }
    }

    func liveDeleteTutorSession(_ id: String) {
        Task {
            do {
                if liveSessionIDs.contains(id) {
                    _ = try await learningRequest("/learning/tutor/sessions/\(id)", "DELETE")
                }
                liveSessionIDs.remove(id)
                clearTutorDraft(for: id)
                sessions.removeAll { $0.id == id }
                if sessions.isEmpty { _ = newSession(sources: []) }
                if !sessions.contains(where: { $0.id == tutorSession }), let first = sessions.first {
                    tutorSession = first.id
                }
            } catch {
                learningToast("删除对话失败", error)
            }
        }
    }
}
