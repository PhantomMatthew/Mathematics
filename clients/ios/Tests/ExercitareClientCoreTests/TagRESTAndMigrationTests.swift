import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

/// 第五轮：创建时间范围 / 截止时间校验 / 标签计数口径 / 旧库迁移 / 标签·批量 REST。
@Suite(.serialized)
struct TagRESTAndMigrationTests {
    private func makeClient() -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" }
        )
    }

    private func mistakeJSON(_ id: UUID, tags: [UUID] = []) -> String {
        let tagText = tags.map { "\"\($0.uuidString.lowercased())\"" }.joined(separator: ",")
        return #"{"id":"\#(id.uuidString.lowercased())","subject_id":1,"content":{},"tag_ids":[\#(tagText)]}"#
    }

    // MARK: - 筛选 / 校验 / 计数

    @Test("创建时间范围：按日 → [from, to)，结束日含当天；与搜索/标签/归档组合")
    func createdRangeCombinesWithFilters() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let day1 = cal.date(from: DateComponents(year: 2026, month: 3, day: 1, hour: 10))!
        let day2 = cal.date(from: DateComponents(year: 2026, month: 3, day: 2, hour: 23, minute: 59))!
        let day3 = cal.date(from: DateComponents(year: 2026, month: 3, day: 3, hour: 0))!
        let range = CreatedRange.bounds(fromDay: day1, toDay: day2, calendar: cal)
        #expect(range.from == cal.date(from: DateComponents(year: 2026, month: 3, day: 1)))
        #expect(range.to == cal.date(from: DateComponents(year: 2026, month: 3, day: 3)))
        #expect(CreatedRange.bounds(fromDay: nil, toDay: nil, calendar: cal) == (nil, nil))
        #expect(CreatedRange.validationMessage(fromDay: day3, toDay: day1, calendar: cal) != nil)

        let tag = UUID()
        let a = Mistake(subjectID: 1, content: MistakeContent(stemText: "二次函数"), tagIDs: [tag], createdAt: day1)
        let b = Mistake(subjectID: 1, content: MistakeContent(stemText: "二次函数"), tagIDs: [tag], createdAt: day2, archivedAt: day2)
        let c = Mistake(subjectID: 1, content: MistakeContent(stemText: "二次函数"), tagIDs: [tag], createdAt: day3)
        let d = Mistake(subjectID: 1, content: MistakeContent(stemText: "三角"), tagIDs: [tag], createdAt: day1)
        let all = [a, b, c, d]
        var filter = MistakeFilter(query: "二次", tagIDs: [tag], createdFrom: range.from, createdTo: range.to)
        #expect(filter.apply(to: all).map(\.id) == [a.id])
        filter.archived = .include
        #expect(Set(filter.apply(to: all).map(\.id)) == [a.id, b.id])
        filter.createdTo = nil
        #expect(Set(filter.apply(to: all).map(\.id)) == [a.id, b.id, c.id])
    }

    @Test("截止时间：必须晚于当前，nil=清除合法；N 小时换算")
    func assignmentDueValidation() {
        let now = Date()
        #expect(AssignmentDue.validate(nil, now: now) == nil)
        #expect(AssignmentDue.validate(now.addingTimeInterval(60), now: now) == nil)
        #expect(AssignmentDue.validate(now, now: now) == AssignmentDue.mustBeFutureMessage)
        #expect(AssignmentDue.validate(now.addingTimeInterval(-1), now: now) != nil)
        #expect(AssignmentDue.date(hoursFromNow: 24, now: now) == now.addingTimeInterval(86_400))
        #expect(AssignmentDue.date(hoursFromNow: 0, now: now) == nil)
    }

    @Test("标签错题数只统计未归档错题（本地口径，不用服务端 mistake_count）")
    func tagCountsExcludeArchived() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let tag = try await store.createLocalTag(name: "计算")
        let m1 = try await store.createLocalMistake(subjectID: 1, imageObjectKeys: [])
        let m2 = try await store.createLocalMistake(subjectID: 1, imageObjectKeys: [])
        _ = try await store.applyLocalBatch(ids: [m1.id, m2.id], action: .addTag(tag.id))
        #expect(try await store.tagMistakeCounts()[tag.id] == 2)
        _ = try await store.applyLocalBatch(ids: [m2.id], action: .archive)
        #expect(try await store.tagMistakeCounts()[tag.id] == 1)
        _ = try await store.applyLocalBatch(ids: [m2.id], action: .unarchive)
        #expect(try await store.tagMistakeCounts()[tag.id] == 2)
    }

    // MARK: - 旧库迁移

    @Test("GRDB v6 旧库 → v8：数据保留，score_ratio 从 payload 回填，旧死信新列为 NULL")
    func migratesV6DatabaseToLatest() async throws {
        let queue = try DatabaseQueue()
        try GRDBLocalStore.migrator.migrate(queue, upTo: "syncSchemaV6")
        let mistakeID = UUID().uuidString.lowercased()
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO mistakes (id, subject_id, payload) VALUES (?, 1, ?)",
                           arguments: [mistakeID, #"{"id":"\#(mistakeID)","subject_id":1,"content":{}}"#])
            try db.execute(sql: "INSERT INTO practice_attempts (id, set_id, payload) VALUES ('a1','s1',?)",
                           arguments: [#"{"id":"a1","score_ratio":0.5,"is_correct":false}"#])
            try db.execute(sql: "INSERT INTO practice_attempts (id, set_id, payload) VALUES ('a2','s1',?)",
                           arguments: [#"{"id":"a2","is_correct":true}"#])
            try db.execute(sql: """
                INSERT INTO mutations (mutation_id, scope, entity_type, entity_id, op, client_updated_at, payload, status)
                VALUES (?, 'user_data', 'tag', ?, 'create', '2026-01-01T00:00:00.000Z', '{}', 'DEAD')
                """, arguments: [UUID().uuidString.lowercased(), UUID().uuidString.lowercased()])
        }

        let store = try GRDBLocalStore(dbQueue: queue)

        #expect(try await store.fetchMistakes().map { $0.id.uuidString.lowercased() } == [mistakeID])
        #expect(try await queue.read { try String.fetchAll($0, sql: "SELECT id FROM practice_attempts ORDER BY id") } == ["a1", "a2"])
        let ratios = try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, score_ratio FROM practice_attempts ORDER BY id")
                .map { ($0["id"] as String, $0["score_ratio"] as Double?) }
        }
        #expect(ratios[0].1 == 0.5)
        #expect(ratios[1].1 == nil)
        let dead = try await store.fetchDeadMutations()
        try #require(dead.count == 1)
        #expect(dead[0].errorCode == nil && dead[0].errorMessage == nil)
        try await store.markFailed(mutationID: dead[0].mutationID, code: "TAG_NAME_DUPLICATE", message: "dup")
        #expect(try await store.fetchDeadMutations().first?.errorCode == "TAG_NAME_DUPLICATE")
    }

    // MARK: - 标签 / 批量 REST

    @Test("标签 REST：列表含 mistake_count；创建 201；改名/排序；删除返回 detached；本地先校验名称")
    func tagCRUD() async throws {
        let tagID = UUID()
        let methods = TokenRefreshTests.LockedBox<[String]>([])
        StubURLProtocol.setHandler(forPath: "/tags") { request in
            methods.withLock { $0.append(request.httpMethod ?? "") }
            if request.httpMethod == "POST" {
                let body = try? JSONSerialization.jsonObject(with: StubURLProtocolSupport.bodyData(request) ?? Data()) as? [String: Any]
                #expect(body?["name"] as? String == "计算")
                return StubURLProtocolSupport.jsonResponse(request, status: 201, json: #"{"id":"\#(tagID.uuidString.lowercased())","name":"计算","type":"CUSTOM","sort_order":0}"#)
            }
            return StubURLProtocolSupport.jsonResponse(request, json: #"{"items":[{"id":"\#(tagID.uuidString.lowercased())","name":"计算","system":false,"mistake_count":4}]}"#)
        }
        let client = makeClient()
        #expect(try await client.listTags().first?.mistakeCount == 4)
        #expect(try await client.createTag(id: tagID, name: "  计算 ").name == "计算")
        await #expect(throws: TagRules.Violation.nameInvalid) { try await client.createTag(name: String(repeating: "x", count: 21)) }

        StubURLProtocol.setHandler(forPath: "/tags/\(tagID.uuidString.lowercased())") { request in
            if request.httpMethod == "DELETE" { return StubURLProtocolSupport.jsonResponse(request, json: #"{"detached_mistakes":3}"#) }
            #expect(request.httpMethod == "PATCH")
            return StubURLProtocolSupport.jsonResponse(request, json: #"{"id":"\#(tagID.uuidString.lowercased())","name":"新名","sort_order":2}"#)
        }
        let renamed = try await client.updateTag(id: tagID, name: "新名", sortOrder: 2)
        #expect(renamed.name == "新名" && renamed.sortOrder == 2)
        #expect(try await client.deleteTag(id: tagID) == 3)
    }

    @Test("标签 REST 错误码：400/403/404/409/413 映射为 TagRules.Violation")
    func tagErrorMapping() async throws {
        let client = makeClient()
        let cases: [(Int, String, TagRules.Violation)] = [
            (400, "TAG_NAME_INVALID", .nameInvalid), (403, "TAG_READONLY", .readonly),
            (404, "TAG_NOT_FOUND", .notFound), (409, "TAG_NAME_DUPLICATE", .nameDuplicate),
            (409, "TAG_LIMIT_EXCEEDED", .limitExceeded), (409, "TAG_LIMIT_PER_MISTAKE", .limitPerMistake),
            (413, "BATCH_TOO_LARGE", .batchTooLarge),
        ]
        let tag = UUID()
        for (status, code, expected) in cases {
            StubURLProtocol.setHandler(forPath: "/tags/\(tag.uuidString.lowercased())") { request in
                StubURLProtocolSupport.jsonResponse(request, status: status, json: #"{"code":"\#(code)","message":"m"}"#)
            }
            await #expect(throws: expected) { try await client.updateTag(id: tag, name: "ok") }
        }
    }

    @Test("PUT/DELETE /mistakes/{id}/tags/{tag_id} 返回最新错题；404 TAG_NOT_FOUND 与 409 上限")
    func mistakeTagEndpoints() async throws {
        let mistake = UUID(), tag = UUID()
        let path = "/mistakes/\(mistake.uuidString.lowercased())/tags/\(tag.uuidString.lowercased())"
        let methods = TokenRefreshTests.LockedBox<[String]>([])
        StubURLProtocol.setHandler(forPath: path) { request in
            methods.withLock { $0.append(request.httpMethod ?? "") }
            let tags = request.httpMethod == "PUT" ? [tag] : []
            return StubURLProtocolSupport.jsonResponse(request, json: self.mistakeJSON(mistake, tags: tags))
        }
        let client = makeClient()
        #expect(try await client.addTag(mistakeID: mistake, tagID: tag).tagIDs == [tag])
        #expect(try await client.removeTag(mistakeID: mistake, tagID: tag).tagIDs?.isEmpty == true)
        #expect(methods.get() == ["PUT", "DELETE"])

        StubURLProtocol.setHandler(forPath: path) { request in
            StubURLProtocolSupport.jsonResponse(request, status: 409, json: #"{"code":"TAG_LIMIT_PER_MISTAKE","message":"m"}"#)
        }
        await #expect(throws: TagRules.Violation.limitPerMistake) { try await client.addTag(mistakeID: mistake, tagID: tag) }
    }

    @Test("批量：部分成功 200 解析逐项结果；ids 去重/超限本地拦截；add_tag 带 tag_id")
    func batchPartialSuccess() async throws {
        let ok = UUID(), missing = UUID(), full = UUID(), tag = UUID()
        let sent = TokenRefreshTests.LockedBox<Data?>(nil)
        StubURLProtocol.setHandler(forPath: "/mistakes/batch") { request in
            sent.withLock { $0 = StubURLProtocolSupport.bodyData(request) }
            return StubURLProtocolSupport.jsonResponse(request, json: """
                {"succeeded":1,"failed":2,"results":[
                 {"id":"\(ok.uuidString.lowercased())","status":"ok","changed":true,"sync_seq":42},
                 {"id":"\(missing.uuidString.lowercased())","status":"not_found","changed":false},
                 {"id":"\(full.uuidString.lowercased())","status":"error","changed":false,"code":"TAG_LIMIT_PER_MISTAKE","message":"m"}]}
                """)
        }
        let client = makeClient()
        let result = try await client.batchMistakes(ids: [ok, missing, full, ok], action: .addTag(tag))
        #expect(result.succeeded == 1 && result.failed == 2)
        #expect(result.results[0].syncSeq == 42 && result.results[0].changed)
        #expect(result.results[1].status == .notFound)
        #expect(result.results[2].code == "TAG_LIMIT_PER_MISTAKE")
        let sentData = try #require(sent.get())
        let body = try #require(JSONSerialization.jsonObject(with: sentData) as? [String: Any])
        #expect((body["ids"] as? [String])?.count == 3)
        #expect(body["action"] as? String == "add_tag")
        #expect(body["tag_id"] as? String == tag.uuidString.lowercased())

        await #expect(throws: TagRules.Violation.batchTooLarge) {
            try await client.batchMistakes(ids: (0..<101).map { _ in UUID() }, action: .archive)
        }
        await #expect(throws: APIClient.APIError.self) { try await client.batchMistakes(ids: [], action: .delete) }
    }

    @Test("GET /mistakes：q/tag_ids/created_from/created_to/archived 参数；非法 q 本地拦截")
    func listMistakesQuery() async throws {
        let tag1 = UUID(), tag2 = UUID()
        let query = TokenRefreshTests.LockedBox<[String: String]>([:])
        StubURLProtocol.setHandler(forPath: "/mistakes") { request in
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            query.withLock { $0 = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }) }
            return StubURLProtocolSupport.jsonResponse(request, json: #"{"items":[],"next_cursor":"c2","has_more":true}"#)
        }
        let client = makeClient()
        let from = Date(timeIntervalSince1970: 1_772_323_200)
        let page = try await client.listMistakes(MistakeListQuery(
            q: " 100% ", tagIDs: [tag1, tag2], createdFrom: from, createdTo: from.addingTimeInterval(86_400),
            archived: .only, limit: 20))
        #expect(page.nextCursor == "c2" && page.hasMore == true)
        let sent = query.get()
        #expect(sent["q"] == "100%")
        #expect(sent["tag_ids"] == "\(tag1.uuidString.lowercased()),\(tag2.uuidString.lowercased())")
        #expect(sent["created_from"] == "2026-03-01T00:00:00Z")
        #expect(sent["created_to"] == "2026-03-02T00:00:00Z")
        #expect(sent["archived"] == "only")

        _ = try await client.listMistakes()
        #expect(query.get()["archived"] == nil)
        await #expect(throws: APIClient.APIError.self) {
            try await client.listMistakes(MistakeListQuery(q: String(repeating: "a", count: 51)))
        }
    }
}
