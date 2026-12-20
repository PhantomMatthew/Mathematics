import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

/// 第三轮：通知偏好 / 作业提醒与催交 / 标签·搜索·归档·批量。
@Suite(.serialized)
struct NotificationNudgeTagTests {
    private func makeClient() -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" }
        )
    }

    private func json(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - E 通知偏好

    @Test("通知偏好：解码缺省为开；PUT 整体替换，取消免打扰编码为 null")
    func preferencesCodec() async throws {
        let decoded = try JSONCoding.makeDecoder().decode(NotificationPreferences.self, from: Data(
            #"{"categories":{"review":false},"quiet_hours":{"start":"22:00","end":"07:00","timezone":"Asia/Shanghai"}}"#.utf8))
        #expect(!decoded.review && decoded.assignment && decoded.system)
        #expect(decoded.quietHours?.crossesMidnight == true)

        let body = TokenRefreshTests.LockedBox<Data?>(nil)
        StubURLProtocol.setHandler(forPath: "/notifications/preferences") { request in
            if request.httpMethod == "PUT" { body.withLock { $0 = StubURLProtocolSupport.bodyData(request) } }
            return StubURLProtocolSupport.jsonResponse(request, json: #"{"categories":{"review":true,"assignment":true,"system":false},"quiet_hours":null}"#)
        }
        let saved = try await makeClient().putNotificationPreferences(NotificationPreferences(system: false))
        #expect(!saved.system && saved.quietHours == nil)
        let sent = try json(try #require(body.get()))
        #expect((sent["categories"] as? [String: Bool])?.count == 3)
        #expect(sent["quiet_hours"] is NSNull)
    }

    @Test("免打扰校验：时间格式、start≠end、时区；错误码文案")
    func quietHoursValidation() {
        #expect(QuietHours(start: "22:00", end: "07:00", timezone: "Asia/Shanghai").validate() == nil)
        #expect(QuietHours(start: "25:00", end: "07:00", timezone: "Asia/Shanghai").validate() == .invalidTime)
        #expect(QuietHours(start: "9:00", end: "07:00", timezone: "Asia/Shanghai").validate() == .invalidTime)
        #expect(QuietHours(start: "08:00", end: "08:00", timezone: "Asia/Shanghai").validate() == .invalidQuietHours)
        #expect(QuietHours(start: "08:00", end: "09:00", timezone: "Mars/Base").validate() == .invalidTimezone)
        #expect(QuietHours().timezone == TimeZone.current.identifier)
        #expect(NotificationErrorMessages.message(for: APIClient.APIError.badRequest(code: "INVALID_QUIET_HOURS", message: nil)).contains("开始"))
    }

    // MARK: - F 提醒偏移 / PATCH / 催交

    @Test("提醒偏移：规范化（去重/1..168/最多3/升序）；无截止时不提交")
    func reminderOffsets() throws {
        #expect(ReminderOffsets.normalized([48, 0, 24, 24, 200, 1, 6]) == [1, 6, 24])
        #expect(ReminderOffsets.isValid([24, 48]) && !ReminderOffsets.isValid([0]) && !ReminderOffsets.isValid([1, 2, 3, 4]))
        #expect(ReminderOffsets.payload([24], dueAt: nil) == nil)
        #expect(ReminderOffsets.payload([], dueAt: Date()) == [])
        let body = CreateAssignmentRequest(title: "t", kpID: 1, dueAt: Date(), reminderOffsetsHours: [])
        let obj = try json(try JSONCoding.makeEncoder().encode(body))
        #expect((obj["reminder_offsets_hours"] as? [Int]) == [])
    }

    @Test("PATCH 作业：清除截止编码为 null，保持则省略键；409 撤回文案")
    func patchAssignment() async throws {
        let clear = try json(try JSONCoding.makeEncoder().encode(UpdateAssignmentRequest(due: .clear)))
        #expect(clear["due_at"] is NSNull && clear["reminder_offsets_hours"] == nil)
        let keep = try json(try JSONCoding.makeEncoder().encode(UpdateAssignmentRequest(reminderOffsetsHours: [24])))
        #expect(keep["due_at"] == nil)

        StubURLProtocol.setHandler(forPath: "/assignments/a1") { request in
            #expect(request.httpMethod == "PATCH")
            return StubURLProtocolSupport.jsonResponse(request, json: #"{"id":"a1","title":"T","kp_id":1,"reminder_offsets_hours":[24,48]}"#)
        }
        let updated = try await makeClient().updateAssignment(id: "a1", UpdateAssignmentRequest(reminderOffsetsHours: [24, 48]))
        #expect(updated.reminderOffsetsHours == [24, 48])
        #expect(ReminderOffsets.summary([]) == "不提醒")

        StubURLProtocol.setHandler(forPath: "/assignments/a2") { request in
            StubURLProtocolSupport.jsonResponse(request, status: 409, json: #"{"code":"ASSIGNMENT_WITHDRAWN","message":"x"}"#)
        }
        do {
            _ = try await makeClient().updateAssignment(id: "a2", UpdateAssignmentRequest(due: .clear))
            Issue.record("应抛出")
        } catch {
            #expect(OrgErrorMessages.message(for: error).contains("撤回"))
        }
    }

    @Test("催交：notified 文案；429 读取 retry_after_s → X小时后可再次催交；过期 409")
    func nudge() async throws {
        StubURLProtocol.setHandler(forPath: "/assignments/n1/nudge") { request in
            StubURLProtocolSupport.jsonResponse(request, json: #"{"notified":0}"#)
        }
        let ok = try await makeClient().nudgeAssignment(id: "n1")
        #expect(ok.message == "没有未完成的学生")
        #expect(NudgeResult(notified: 3).message.contains("3"))

        StubURLProtocol.setHandler(forPath: "/assignments/n2/nudge") { request in
            StubURLProtocolSupport.jsonResponse(request, status: 429, json: #"{"code":"NUDGE_TOO_SOON","message":"x","retry_after_s":19800}"#)
        }
        do {
            _ = try await makeClient().nudgeAssignment(id: "n2")
            Issue.record("应抛出")
        } catch {
            #expect(OrgErrorMessages.message(for: error, context: .nudge) == "6 小时后可再次催交")
        }
        #expect(OrgErrorMessages.message(forCode: "ASSIGNMENT_EXPIRED")?.contains("7 天") == true)
        #expect(OrgErrorMessages.nudgeCooldownMessage(retryAfterSeconds: 1200) == "20 分钟后可再次催交")
    }

    // MARK: - G 标签规则 / 过滤

    @Test("标签规则：trim、≤20、控制字符；本地创建：大小写重名 409、系统标签只读、上限 50")
    func tagRulesLocal() async throws {
        #expect(TagRules.normalizedName("  错题 ") == "错题")
        #expect(TagRules.normalizedName(String(repeating: "a", count: 21)) == nil)
        #expect(TagRules.normalizedName("a\u{0007}b") == nil)

        let store = try GRDBLocalStore.makeInMemory()
        _ = try await store.createLocalTag(name: "Algebra")
        await #expect(throws: TagRules.Violation.nameDuplicate) { try await store.createLocalTag(name: " algebra ") }
        for i in 1..<TagRules.maxTagsPerUser { _ = try await store.createLocalTag(name: "t\(i)") }
        await #expect(throws: TagRules.Violation.limitExceeded) { try await store.createLocalTag(name: "overflow") }

        let sys = UUID()
        try await store.applyChanges([PullChange(syncSeq: 1, entityType: "tag", entityID: sys, op: .upsert,
            payload: .object(["id": .string(sys.uuidString.lowercased()), "name": .string("系统"), "user_id": .null, "sort_order": .int(0)]))],
            nextCursor: 1, scope: .userData)
        await #expect(throws: TagRules.Violation.readonly) { try await store.renameLocalTag(id: sys, name: "x") }
    }

    @Test("过滤：q 命中 我的答案/知识点名且字面量；tag_ids AND；归档三态；时间 [from,to)")
    func filterSemantics() {
        let t1 = UUID(), t2 = UUID()
        let base = Date(timeIntervalSince1970: 1_000)
        let a = Mistake(subjectID: 1, content: MistakeContent(stemText: "x", myAnswer: "50%off"), tagIDs: [t1, t2], kpIDs: [7], createdAt: base)
        let b = Mistake(subjectID: 1, content: MistakeContent(stemText: "y"), tagIDs: [t1], createdAt: base.addingTimeInterval(100), archivedAt: base)
        let all = [a, b]
        #expect(MistakeFilter().apply(to: all).map(\.id) == [a.id], "默认排除归档")
        #expect(MistakeFilter(archived: .only).apply(to: all).map(\.id) == [b.id])
        #expect(MistakeFilter(archived: .include).apply(to: all).count == 2)
        #expect(MistakeFilter(query: "50%").apply(to: all).map(\.id) == [a.id])
        #expect(MistakeFilter(query: "%").apply(to: all).map(\.id) == [a.id])
        #expect(MistakeFilter(query: "_").apply(to: all).isEmpty)
        #expect(MistakeFilter(query: "二次函数").apply(to: all, kpNames: [7: "二次函数"]).map(\.id) == [a.id])
        #expect(MistakeFilter(tagIDs: [t1, t2], archived: .include).apply(to: all).map(\.id) == [a.id])
        #expect(MistakeFilter(archived: .include, createdFrom: base, createdTo: base.addingTimeInterval(100)).apply(to: all).map(\.id) == [a.id])
    }

    // MARK: - G 批量 / 归档 / 死信

    @Test("归档错题不计入知识点关联数/掌握度，取消归档后恢复")
    func archivedExcludedFromOverlayStats() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        var m = try await store.createLocalMistake(subjectID: 1, imageObjectKeys: [])
        m.kpIDs = [7]
        try await store.updateLocalMistake(m)
        #expect(try await store.fetchKnowledgeOverlayStats()[7]?.mistakeCount == 1)
        _ = try await store.applyLocalBatch(ids: [m.id], action: .archive)
        #expect(try await store.fetchKnowledgeOverlayStats()[7] == nil)
        _ = try await store.applyLocalBatch(ids: [m.id], action: .unarchive)
        #expect(try await store.fetchKnowledgeOverlayStats()[7]?.mistakeCount == 1)
    }

    @Test("批量：加标签幂等+每题≤10；归档带 archived 入队；删除用墓碑；缺失 id 为 not_found；>100 抛 413")
    func batchOps() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let tag = try await store.createLocalTag(name: "T")
        let m1 = try await store.createLocalMistake(subjectID: 1, imageObjectKeys: [])
        let m2 = try await store.createLocalMistake(subjectID: 1, imageObjectKeys: [])
        let ghost = UUID()

        let r1 = try await store.applyLocalBatch(ids: [m1.id, m2.id, ghost], action: .addTag(tag.id))
        #expect(r1.succeeded == 2 && r1.failed == 1)
        #expect(r1.results.last?.status == .notFound)
        let r2 = try await store.applyLocalBatch(ids: [m1.id], action: .addTag(tag.id))
        #expect(r2.results.first?.changed == false)
        #expect(try await store.fetchMistakes(tagID: tag.id).count == 2)

        _ = try await store.applyLocalBatch(ids: [m1.id], action: .archive)
        let archived = try #require(try await store.fetchMistake(id: m1.id))
        #expect(archived.isArchived)
        let pending = try await store.pendingMutations(for: .userData, limit: 50)
        let archiveMutation = try #require(pending.first { m in
            if case .object(let obj) = m.payload, m.entityID == m1.id { return obj["archived"] == .bool(true) }
            return false
        })
        #expect(archiveMutation.op == .update)

        _ = try await store.applyLocalBatch(ids: [m2.id], action: .removeTag(tag.id))
        #expect(try await store.fetchMistakes(tagID: tag.id).count == 1)

        var full = m1
        full.tagIDs = (0..<11).map { _ in UUID() }
        await #expect(throws: TagRules.Violation.limitPerMistake) { try await store.updateLocalMistake(full) }

        let del = try await store.applyLocalBatch(ids: [m2.id], action: .delete)
        #expect(del.succeeded == 1)
        #expect(try await store.fetchMistake(id: m2.id) == nil)
        let tombstone = try await store.pendingMutations(for: .userData, limit: 50).first { $0.entityID == m2.id && $0.op == .delete }
        #expect(tombstone != nil)

        await #expect(throws: TagRules.Violation.batchTooLarge) {
            try await store.applyLocalBatch(ids: (0..<101).map { _ in UUID() }, action: .archive)
        }
    }

    @Test("删除标签：本地摘除错题上的引用并入队 delete")
    func deleteTagDetaches() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let tag = try await store.createLocalTag(name: "T")
        let m = try await store.createLocalMistake(subjectID: 1, imageObjectKeys: [], tagIDs: [tag.id])
        try await store.deleteLocalTag(id: tag.id)
        #expect(try await store.fetchMistake(id: m.id)?.tagIDs == [])
    }

    @Test("死信：条目级 error 的 code/message 落库并展示中文原因")
    func deadLetterReason() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        _ = try await store.createLocalTag(name: "T")
        let mutation = try #require(try await store.pendingMutations(for: .userData, limit: 5).first)
        try await store.markFailed(mutationID: mutation.mutationID, code: "TAG_NAME_DUPLICATE", message: "dup")
        let dead = try #require(try await store.fetchDeadMutations().first)
        #expect(dead.errorCode == "TAG_NAME_DUPLICATE")
        #expect(dead.reasonText == "已有同名标签（不区分大小写）")
        #expect(TagRules.displayReason(code: "WEIRD", message: "原文") == "原文")
    }
}
