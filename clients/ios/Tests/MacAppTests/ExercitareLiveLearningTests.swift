import ExercitareClientCore
import XCTest
@testable import ExercitareMac

@MainActor
final class ExercitareLiveLearningTests: XCTestCase {
    private func makeStore() throws -> (ExercitareStore, String) {
        let env = AppEnvironment.live(tokenStore: InMemoryTokenStore(), localStore: try GRDBLocalStore.makeInMemory())
        let store = ExercitareStore(env: env)
        let id = UUID().uuidString.lowercased()
        let remote = Mistake(
            id: try XCTUnwrap(UUID(uuidString: id)),
            subjectID: 1,
            content: MistakeContent(stemText: #"求 \(x+1=2\) 中 \(x\) 的值"#, answer: "1"),
            ocrStatus: .done,
            difficulty: 3
        )
        store.mistakes = [ExercitareMap.mistake(remote, plan: nil, due: false)]
        store.liveOriginals[id] = remote
        return (store, id)
    }

    private func wait(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("等待状态超时")
    }

    func testTutorRequiresPreviewBeforeRealMessage() async throws {
        let (s, mistakeID) = try makeStore()
        var calls: [(String, String, [String: JSONValue]?)] = []
        s.learningRequestOverride = { path, method, body in
            calls.append((path, method, body))
            let sid = body?["id"]?.stringValue ?? s.tutorSession
            let sources = body?["sources"] ?? .array([])
            switch (path, method) {
            case ("/learning/tutor/sessions", "POST"):
                return .object(["id": .string(sid), "sources": sources, "messages": .array([])])
            case ("/learning/tutor/sessions/\(sid)/preview", "POST"):
                return .object([
                    "preview_token": .string("preview-token"),
                    "messages": .array([]),
                    "disclosure": .string("test preview"),
                ])
            case ("/learning/tutor/sessions/\(sid)/messages", "POST"):
                return .object([
                    "id": .string(sid),
                    "sources": sources,
                    "messages": .array([
                        .object(["id": .string("request"), "role": .string("user"), "text": .string("给我提示")]),
                        .object([
                            "id": .string("request"), "role": .string("assistant"), "text": .string("先让等式两边同时减 1"),
                            "uncertainty": .string("请核对原题"),
                            "citations": .array([.object(["kind": .string("mistake"), "id": .string(mistakeID)])]),
                            "provenance": .object(["provider": .string("kimi_coding"), "model": .string("k3.1-pro-highspeed")]),
                        ]),
                    ]),
                ])
            default:
                throw ExercitareLearningFailure.message("unexpected \(method) \(path)")
            }
        }
        let sid = s.newSession(sources: [ExercitareLink(kind: .mistake, id: mistakeID)])
        s.sendTutor("给我提示", to: sid)
        try await wait { s.tutorPreview != nil && !s.currentSession.busy }
        XCTAssertFalse(calls.contains { $0.0.hasSuffix("/messages") })
        let create = try XCTUnwrap(calls.first { $0.0 == "/learning/tutor/sessions" }?.2)
        XCTAssertEqual(create["sources"]?.familyRows.first?["text"]?.stringValue, #"求 \(x+1=2\) 中 \(x\) 的值"#)
        if case .preview = s.modal {} else { XCTFail("应打开服务端预览") }

        s.closeModal()
        s.sendTutor("给我提示", to: sid, confirmed: true)
        try await wait { s.currentSession.messages.count == 2 && !s.currentSession.busy }
        XCTAssertTrue(calls.contains { $0.0.hasSuffix("/messages") })
        let send = try XCTUnwrap(calls.first { $0.0.hasSuffix("/messages") }?.2)
        XCTAssertEqual(send["preview_token"], .string("preview-token"))
        XCTAssertEqual(send["external_consent"], .bool(true))
        XCTAssertEqual(s.currentSession.messages.last?.text, "先让等式两边同时减 1")
        XCTAssertEqual(s.currentSession.messages.last?.provider, "kimi_coding")
        XCTAssertEqual(s.currentSession.messages.last?.model, "k3.1-pro-highspeed")
        XCTAssertEqual(s.currentSession.messages.last?.uncertainty, "请核对原题")
    }

    func testTutorModelSelectionPersistsAndInvalidatesPreview() async throws {
        let (s, mistakeID) = try makeStore()
        var calls: [(String, String, [String: JSONValue]?)] = []
        var sources = JSONValue.array([])
        var savedRoute = "alternate"
        s.learningRequestOverride = { path, method, body in
            calls.append((path, method, body))
            let sid = body?["id"]?.stringValue ?? s.tutorSession
            if path == "/learning/tutor/models", method == "GET" {
                return .object(["items": .array([
                    .object(["route_id": .string(""), "label": .string("跟随系统设置"), "provider": .string("kimi"), "model": .string("k3.1-pro-highspeed")]),
                    .object(["route_id": .string("alternate"), "label": .string("GLM"), "provider": .string("glm"), "model": .string("glm-5.4")]),
                ])])
            }
            if path == "/learning/tutor/sessions", method == "POST" {
                sources = body?["sources"] ?? .array([])
                savedRoute = body?["route_id"]?.stringValue ?? ""
                return .object(["id": .string(sid), "sources": sources, "messages": .array([]), "route_id": .string(savedRoute)])
            }
            if path == "/learning/tutor/sessions/\(sid)/model", method == "PUT" {
                savedRoute = body?["route_id"]?.stringValue ?? ""
                return .object(["id": .string(sid), "sources": sources, "messages": .array([]), "route_id": .string(savedRoute)])
            }
            if path == "/learning/tutor/sessions/\(sid)/preview", method == "POST" {
                return .object([
                    "preview_token": .string("route-preview"),
                    "messages": .array([]),
                    "route_id": .string(savedRoute),
                    "model_label": .string(savedRoute.isEmpty ? "跟随系统设置" : "GLM"),
                    "provider": .string(savedRoute.isEmpty ? "kimi" : "glm"),
                    "model": .string(savedRoute.isEmpty ? "k3.1-pro-highspeed" : "glm-5.4"),
                ])
            }
            throw ExercitareLearningFailure.message("unexpected \(method) \(path)")
        }

        await s.liveLoadTutorModels()
        XCTAssertEqual(s.tutorModelOptions.map(\.id), ["", "alternate"])
        let sid = s.newSession(sources: [ExercitareLink(kind: .mistake, id: mistakeID)])
        s.selectTutorModel("alternate", sessionID: sid)
        let inherited = s.newSession(sources: [])
        XCTAssertEqual(s.session(inherited)?.routeID, "alternate")
        s.tutorSession = sid

        s.sendTutor("给我提示", to: sid)
        try await wait { s.tutorPreview != nil && s.session(sid)?.busy == false }
        let create = try XCTUnwrap(calls.first { $0.0 == "/learning/tutor/sessions" }?.2)
        XCTAssertEqual(create["route_id"], .string("alternate"))
        XCTAssertEqual(s.tutorPreview?["model_label"], .string("GLM"))

        s.selectTutorModel("", sessionID: sid)
        try await wait { savedRoute.isEmpty && s.session(sid)?.busy == false }
        XCTAssertNil(s.tutorPreview)
        s.sendTutor("给我提示", to: sid, confirmed: true)
        XCTAssertFalse(calls.contains { $0.0.hasSuffix("/messages") })
        let update = try XCTUnwrap(calls.first { $0.1 == "PUT" }?.2)
        XCTAssertEqual(update["route_id"], .string(""))
    }

    private func sessionValue(_ sid: String, _ body: [String: JSONValue]?) -> JSONValue {
        .object(["id": .string(sid), "sources": body?["sources"] ?? .array([]), "messages": .array([]),
                 "route_id": body?["route_id"] ?? .string("")])
    }

    func testLogoutClearsTutorStateAndHistoryReloadsForNextAccount() async throws {
        let (s, _) = try makeStore()
        var account = "alice-session"
        s.learningRequestOverride = { path, _, _ in
            if path == "/learning/tutor/sessions" { return .object(["items": .array([.object(["id": .string(account)])])]) }
            if path == "/learning/tutor/models" {
                return .object(["items": .array([.object(["route_id": .string(""), "label": .string("默认")])])])
            }
            return self.sessionValue(account, nil)
        }
        await s.liveLoadTutorSessions()
        await s.liveLoadTutorModels()
        s.setTutorDraft("alice 的草稿", for: account)

        s.liveLogout()
        XCTAssertTrue(s.sessions.isEmpty)
        XCTAssertTrue(s.tutorDrafts.isEmpty)
        XCTAssertTrue(s.tutorModelOptions.isEmpty)

        account = "bob-session"
        await s.liveLoadTutorSessions()
        XCTAssertEqual(s.sessions.map(\.id), ["bob-session"])
    }

    func testLogoutDuringPreviewDiscardsLateResponse() async throws {
        let (s, mistakeID) = try makeStore()
        var release: CheckedContinuation<Void, Never>?
        var paths: [String] = []
        s.learningRequestOverride = { path, _, body in
            paths.append(path)
            await withCheckedContinuation { release = $0 }
            return self.sessionValue(body?["id"]?.stringValue ?? "", body)
        }
        let sid = s.newSession(sources: [ExercitareLink(kind: .mistake, id: mistakeID)])
        s.sendTutor("给我提示", to: sid)
        try await wait { release != nil }
        s.liveLogout()
        release?.resume()
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertTrue(s.sessions.isEmpty)
        XCTAssertNil(s.tutorPreview)
        XCTAssertEqual(paths, ["/learning/tutor/sessions"])
    }

    func testDeletingSessionDuringPreviewDoesNotCrash() async throws {
        let (s, mistakeID) = try makeStore()
        var release: CheckedContinuation<Void, Never>?
        s.learningRequestOverride = { path, _, body in
            if path.hasSuffix("/preview") {
                await withCheckedContinuation { release = $0 }
                return .object(["preview_token": .string("late")])
            }
            return self.sessionValue(body?["id"]?.stringValue ?? "", body)
        }
        let sid = s.newSession(sources: [ExercitareLink(kind: .mistake, id: mistakeID)])
        s.sendTutor("给我提示", to: sid)
        try await wait { release != nil }
        s.sessions = []
        release?.resume()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(s.tutorPreview)
        XCTAssertNil(s.modal)
    }

    func testFirstPreviewKeepsRevealChoice() async throws {
        let (s, mistakeID) = try makeStore()
        var previewBody: [String: JSONValue]?
        s.learningRequestOverride = { path, _, body in
            if path.hasSuffix("/preview") { previewBody = body; return .object(["preview_token": .string("t")]) }
            return self.sessionValue(body?["id"]?.stringValue ?? "", body)
        }
        let sid = s.newSession(sources: [ExercitareLink(kind: .mistake, id: mistakeID)])
        s.toggleReveal(sid)
        s.sendTutor("给我答案", to: sid)
        try await wait { s.tutorPreview != nil }
        XCTAssertEqual(previewBody?["reveal_answer"], .bool(true))
        XCTAssertEqual(s.session(sid)?.reveal, true)
    }

    func testModelListCanRetryAfterFailure() async throws {
        let (s, _) = try makeStore()
        var fail = true
        s.learningRequestOverride = { _, _, _ in
            if fail { throw ExercitareLearningFailure.message("offline") }
            return .object(["items": .array([.object(["route_id": .string(""), "label": .string("默认")])])])
        }
        await s.liveLoadTutorModels()
        XCTAssertTrue(s.tutorModelLoadFailed)
        fail = false
        await s.liveLoadTutorModels()
        XCTAssertFalse(s.tutorModelLoadFailed)
        XCTAssertEqual(s.tutorModelOptions.count, 1)
    }

    func testRemovedModelBlocksNewSessionWithClearMessage() async throws {
        let (s, mistakeID) = try makeStore()
        var paths: [String] = []
        s.learningRequestOverride = { path, _, _ in
            paths.append(path)
            return .object(["items": .array([.object(["route_id": .string(""), "label": .string("默认")])])])
        }
        s.lastTutorRouteID = "removed"
        let sid = s.newSession(sources: [ExercitareLink(kind: .mistake, id: mistakeID)])
        s.sendTutor("给我提示", to: sid)
        try await wait { s.toastText != nil }
        XCTAssertTrue(s.toastText?.contains("所选模型已下线") == true)
        XCTAssertEqual(paths, ["/learning/tutor/models"])
    }

    func testFailedModelSwitchRestoresPreviousPreference() async throws {
        let (s, _) = try makeStore()
        s.learningRequestOverride = { _, _, _ in throw ExercitareLearningFailure.message("offline") }
        s.applyTutorSession(.object(["id": .string("old"), "route_id": .string("kimi")]))
        s.lastTutorRouteID = "glm"
        s.selectTutorModel("", sessionID: "old")
        try await wait { s.session("old")?.busy == false }
        XCTAssertEqual(s.session("old")?.routeID, "kimi")
        XCTAssertEqual(s.lastTutorRouteID, "glm")
    }

    func testAssessmentPreviewGradeAndManualFinalize() async throws {
        let (s, mistakeID) = try makeStore()
        var calls: [(String, String, [String: JSONValue]?)] = []
        let rubricID = UUID().uuidString.lowercased()
        s.learningRequestOverride = { path, method, body in
            calls.append((path, method, body))
            let aid = s.assess.remoteID ?? body?["id"]?.stringValue ?? ""
            let source = JSONValue.object([
                "kind": .string("mistake"), "id": .string(mistakeID), "text": .string("求 $x+1=2$ 中 $x$ 的值"),
            ])
            let rubric: JSONValue = .array([
                .object(["id": .string(rubricID), "criterion": .string("等式变形"), "max_points": .number(5)]),
            ])
            let base: [String: JSONValue] = [
                "id": .string(aid), "source": source, "mode": .string("handwritten"),
                "transcript": .string("x+1=2，所以 x=1"), "transcript_confirmed": .bool(true),
                "rubric": rubric,
                "grade": .null,
                "final_decision": .null,
            ]
            if path == "/learning/assessments", method == "POST" { return .object(base) }
            if path.hasSuffix("/transcription") || path.hasSuffix("/rubric") { return .object(base) }
            if path.hasSuffix("/preview") {
                return .object(["preview_token": .string("assessment-token"), "messages": .array([])])
            }
            if path.hasSuffix("/grade") {
                var value = base
                value["grade"] = .object([
                    "steps": .array([
                        .object([
                            "id": .string(rubricID), "points": .number(5),
                            "evidence": .string("x+1=2，所以 x=1"), "feedback": .string("步骤完整"),
                        ]),
                    ]),
                ])
                return .object(value)
            }
            if path.hasSuffix("/finalize") {
                var value = base
                value["final_decision"] = .object([
                    "decision": .string("accepted"), "note": .string("本人确认"),
                    "steps": .array([
                        .object(["id": .string(rubricID), "points": .number(5), "evidence": .string("x+1=2，所以 x=1")]),
                    ]),
                ])
                return .object(value)
            }
            throw ExercitareLearningFailure.message("unexpected \(method) \(path)")
        }

        s.startAssess(mistakeID)
        try await wait { s.assess.remoteID != nil && !s.assess.busy }
        XCTAssertEqual(s.assess.step, 1)
        XCTAssertNil(s.assess.result)
        XCTAssertFalse(s.assess.saved)
        s.assess.confirmed = true
        s.assess.rubric = [ExercitareRubricItem(id: try XCTUnwrap(UUID(uuidString: rubricID)), criterion: "等式变形", max: 5)]
        s.assessGo(2)
        try await wait { s.assess.step == 2 }
        s.assessRun()
        try await wait { s.assessmentPreview != nil && !s.assess.busy }
        XCTAssertFalse(calls.contains { $0.0.hasSuffix("/grade") })

        s.closeModal()
        s.confirmAssessmentPreview()
        try await wait { s.assess.result != nil && !s.assess.busy }
        XCTAssertEqual(s.assess.result?.first?.points, 5)
        s.assess.decision = "accepted"
        s.assess.note = "本人确认"
        s.assessSave()
        try await wait { s.assess.saved }
        XCTAssertTrue(calls.contains { $0.0.hasSuffix("/finalize") })
        XCTAssertEqual(s.mistake(mistakeID)?.history.first?.type, "分步评估")
    }
}
