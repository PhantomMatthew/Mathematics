import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

/// 部分得分 / 推送路由 / 撤回 / 防差分提示。
@Suite(.serialized)
struct PartialCreditAndPushTests {
    // MARK: - 部分得分

    @Test("result 解码：earned/total、score_ratio、rubric；缺省回退旧行为")
    func resultDecodingAndFallback() throws {
        let json = """
        {"set":{"id":"\(UUID().uuidString)","title":"T","status":"FINISHED","score":70},
         "earned":3.5,"total":5,
         "items":[
          {"item_id":"\(UUID().uuidString)","seq":1,"is_correct":false,"score_ratio":0.5,
           "rubric":[{"point":"列式","awarded":true,"reason":"对"},{"point":"结果","awarded":false}]},
          {"item_id":"\(UUID().uuidString)","seq":2,"is_correct":true,"score_ratio":1},
          {"item_id":"\(UUID().uuidString)","seq":3,"is_correct":false},
          {"item_id":"\(UUID().uuidString)","seq":4}
         ]}
        """
        let result = try JSONCoding.makeDecoder().decode(PracticeResult.self, from: Data(json.utf8))
        #expect(result.earnedText == "3.5 / 5")
        let verdicts = result.items.map(\.verdict)
        #expect(verdicts == [.partial, .correct, .incorrect, .pending])
        #expect(result.items[0].rubric?.count == 2)
        #expect(result.items[0].rubric?[1].reason == nil)
        #expect(result.items[0].scorePercentText == "50%")
        #expect(result.items[0].verdictAccessibilityText == "部分正确，得分 50%")
        #expect(result.items[2].scorePercentText == nil)

        let legacy = PracticeResult(set: result.set, items: [])
        #expect(legacy.earnedText == nil)
    }

    @Test("verdict 边界：0.999 视为正确，0 为错误")
    func verdictBoundaries() {
        #expect(PracticeResultItem(itemID: UUID(), scoreRatio: 0.999).verdict == .correct)
        #expect(PracticeResultItem(itemID: UUID(), scoreRatio: 0.99).verdict == .partial)
        #expect(PracticeResultItem(itemID: UUID(), isCorrect: true, scoreRatio: 0).verdict == .incorrect)
    }

    @Test("practice_attempt 落库 score_ratio 可空列；迁移回填旧行")
    func attemptScoreRatioColumn() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let a = UUID(), b = UUID()
        func change(_ seq: Int64, _ id: UUID, _ ratio: JSONValue?) -> PullChange {
            var obj: [String: JSONValue] = ["id": .string(id.uuidString.lowercased()), "set_id": .string(UUID().uuidString.lowercased())]
            if let ratio { obj["score_ratio"] = ratio }
            return PullChange(syncSeq: seq, entityType: "practice_attempt", entityID: id, op: .upsert, payload: .object(obj))
        }
        try await store.applyChanges([change(1, a, .number(0.5)), change(2, b, nil)], nextCursor: 2, scope: .practiceData)
        #expect(try await store.practiceAttemptScoreRatio(id: a) == 0.5)
        #expect(try await store.practiceAttemptScoreRatio(id: b) == nil)

        try await store.applyChanges([change(3, a, .int(1))], nextCursor: 3, scope: .practiceData)
        #expect(try await store.practiceAttemptScoreRatio(id: a) == 1)

        // 旧库：v6 行无 score_ratio 列，升级后从 payload 回填
        let queue = try DatabaseQueue()
        var old = DatabaseMigrator()
        old = GRDBLocalStore.migrator
        try old.migrate(queue, upTo: "syncSchemaV6")
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO practice_attempts (id, set_id, payload) VALUES ('x', 's', ?)",
                           arguments: [#"{"score_ratio":0.25}"#])
            try db.execute(sql: "INSERT INTO practice_attempts (id, set_id, payload) VALUES ('y', 's', '{}')")
        }
        let upgraded = try GRDBLocalStore(dbQueue: queue)
        let ratios = try await upgraded.dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, score_ratio FROM practice_attempts ORDER BY id")
                .map { ($0["id"] as String, $0["score_ratio"] as Double?) }
        }
        #expect(ratios.count == 2)
        #expect(ratios[0].1 == 0.25)
        #expect(ratios[1].1 == nil)
    }

    // MARK: - 推送路由

    @Test("学生推送：assigned/due_soon/nudge → 练习集；缺失降级")
    func studentRoutes() {
        let set = UUID()
        for type in ["assignment.assigned", "assignment.due_soon", "assignment.nudge"] {
            let route = PushRoute.parse(data: [
                "type": type, "route": "/practice/sets/\(set.uuidString.lowercased())",
                "assignment_id": "a1", "class_id": "c1", "practice_set_id": set.uuidString.lowercased(),
            ])
            #expect(route == .practiceSet(set))
        }
        #expect(PushRoute.parse(data: ["type": "assignment.nudge", "route": "/practice/sets/bad", "class_id": "c1"]) == .classes)
        #expect(PushRoute.parse(data: ["type": "assignment.assigned"]) == .home)
        #expect(PushRoute.parse(data: ["type": "review.due"]) == .home)
        #expect(PushRoute.parse(data: [:]) == .home)
    }

    @Test("教师 due_summary → 班级内作业；缺失降级到班级列表；嵌套 data 与 userInfo")
    func teacherRoutes() {
        #expect(PushRoute.parse(data: ["type": "assignment.due_summary", "route": "/classes/c1/assignments/a9"])
                == .classAssignment(classID: "c1", assignmentID: "a9"))
        #expect(PushRoute.parse(data: ["type": "assignment.due_summary", "class_id": "c1", "assignment_id": "a9"])
                == .classAssignment(classID: "c1", assignmentID: "a9"))
        #expect(PushRoute.parse(data: ["type": "assignment.due_summary", "route": "/classes/c1"]) == .classes)
        let userInfo: [AnyHashable: Any] = [
            "aps": ["alert": "x"],
            "data": ["type": "assignment.due_summary", "route": "/classes/c2/assignments/a3"],
        ]
        #expect(PushRoute.parse(userInfo: userInfo) == .classAssignment(classID: "c2", assignmentID: "a3"))
    }

    // MARK: - 撤回

    private func makeClient() -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" }
        )
    }

    @Test("撤回作业：POST 路径、withdrawn 解码；redispatch 409 文案；学生侧不再有练习入口")
    func withdraw() async throws {
        let method = TokenRefreshTests.LockedBox<String?>(nil)
        StubURLProtocol.setHandler(forPath: "/assignments/a1/withdraw") { request in
            method.withLock { $0 = request.httpMethod }
            return StubURLProtocolSupport.jsonResponse(request, json: #"{"id":"a1","title":"T","kp_id":1,"withdrawn":true}"#)
        }
        StubURLProtocol.setHandler(forPath: "/assignments/a1/redispatch") { request in
            StubURLProtocolSupport.jsonResponse(request, status: 409, json: #"{"code":"ASSIGNMENT_WITHDRAWN","message":"x"}"#)
        }
        let client = makeClient()
        let assignment = try await client.withdrawAssignment(id: "a1")
        #expect(method.get() == "POST")
        #expect(assignment.withdrawn)
        #expect(AssignmentPresentation.statusText(nil, withdrawn: true) == "已撤回")
        do {
            _ = try await client.redispatchAssignment(id: "a1")
            Issue.record("应抛出")
        } catch {
            #expect(OrgErrorMessages.message(for: error) == "该作业已被撤回，不能再修改、催交或重新派发")
        }

        let set = UUID()
        let row = AssignmentStudent(userID: "u", nickname: "n", status: "ASSIGNED", practiceSetID: set, practiceStatus: "READY")
        let live = Assignment(id: "a", title: "T", students: [row])
        var gone = live
        gone.withdrawn = true
        #expect(AssignmentPresentation.practiceSetID(for: live) == set)
        #expect(AssignmentPresentation.practiceSetID(for: gone) == nil)
        #expect(!AssignmentPresentation.isOverdue(gone))
    }

    // MARK: - 防差分

    @Test("班级统计防差分字段解码与提示文案；旧服务端无提示")
    func statsNotice() throws {
        let json = """
        {"class_id":"c1","student_count":10,"snapshot_at":"2026-10-28T20:00:00Z",
         "min_tenure_days":7,"counts_rounded":true,"rounding_step":5}
        """
        let stats = try JSONCoding.makeDecoder().decode(ClassStats.self, from: Data(json.utf8))
        #expect(stats.snapshotAt != nil)
        #expect(stats.minTenureDays == 7)
        let notice = try #require(stats.antiDifferencingNotice)
        #expect(notice.contains("数据截至"))
        #expect(notice.contains("入班满 7 天"))
        #expect(notice.contains("近似值"))
        let old = try JSONCoding.makeDecoder().decode(ClassStats.self, from: Data(#"{"class_id":"c1"}"#.utf8))
        #expect(old.antiDifferencingNotice == nil)
    }

    @Test("REJOIN_COOLDOWN：retry_after_s 优先，转天/小时文案")
    func rejoinCooldown() async throws {
        StubURLProtocol.setHandler(forPath: "/invites/join") { request in
            StubURLProtocolSupport.jsonResponse(request, status: 409, json: #"{"code":"REJOIN_COOLDOWN","message":"x","retry_after_s":172800}"#)
        }
        do {
            _ = try await makeClient().joinInvite(code: "ABC", consent: true)
            Issue.record("应抛出")
        } catch {
            #expect(OrgErrorMessages.message(for: error) == "退出后需等待约 2 天才能重新加入")
        }
        #expect(OrgErrorMessages.rejoinCooldownMessage(retryAfterSeconds: 5400) == "退出后需等待约 2 小时才能重新加入")
    }
}
