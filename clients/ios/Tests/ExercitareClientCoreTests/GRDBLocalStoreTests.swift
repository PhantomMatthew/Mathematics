import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

/// GRDBLocalStore 全流程用例（等价 Android SQLDelight 验收场景）：
/// 真实跑 sqlite（内存数据库）验证 SyncEngine 三大路径——
/// pull 落库（§5.2）、push 逐条裁决（§4.2/§6.3）、410 清库重建（§8.2）。
struct GRDBLocalStoreTests {

    // MARK: - 桩 SyncAPI（与 SyncEngineTests 同构）

    final class StubSyncAPI: SyncAPI, @unchecked Sendable {
        var pushHandler: (SyncScope, [Mutation]) async throws -> PushBatchResult = { scope, mutations in
            PushBatchResult(scope: scope, results: mutations.map {
                MutationResult(mutationID: $0.mutationID, status: .applied, entityID: $0.entityID, syncSeq: 1)
            })
        }
        var pullHandler: (SyncScope, Int64, Int) async throws -> PullPage = { scope, cursor, _ in
            PullPage(scope: scope, changes: [], nextCursor: cursor, hasMore: false)
        }

        private(set) var pullCursors: [Int64] = []

        func push(scope: SyncScope, mutations: [Mutation]) async throws -> PushBatchResult {
            try await pushHandler(scope, mutations)
        }

        func pull(scope: SyncScope, cursor: Int64, limit: Int) async throws -> PullPage {
            pullCursors.append(cursor)
            return try await pullHandler(scope, cursor, limit)
        }
    }

    private func makeMistakePayload(stem: String, subjectID: Int = 1) -> JSONValue {
        .object([
            "id": .string("placeholder"),
            "subject_id": .int(Int64(subjectID)),
            "content": .object(["stem_text": .string(stem)]),
            "mastery": .string("UNMASTERED"),
        ])
    }

    @Test("Exercitare 首次启动复制旧应用数据库")
    func migratesLegacyDatabase() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let legacyDirectory = support.appendingPathComponent(LegacyAppIdentity.bundleIdentifiers[0], isDirectory: true)
        let destination = support.appendingPathComponent("com.phantommatthew.exercitare.macos", isDirectory: true)
            .appendingPathComponent("mistake.sqlite")
        try FileManager.default.createDirectory(at: legacyDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("legacy database".utf8).write(to: legacyDirectory.appendingPathComponent("mistake.sqlite"))
        try Data("wal".utf8).write(to: legacyDirectory.appendingPathComponent("mistake.sqlite-wal"))

        GRDBLocalStore.migrateLegacyDatabase(in: support, to: destination)

        #expect(try Data(contentsOf: destination) == Data("legacy database".utf8))
        #expect(try Data(contentsOf: URL(fileURLWithPath: destination.path + "-wal")) == Data("wal".utf8))
    }

    @Test("SQLite in-flight conflict retains later edit/delete", arguments: [false, true])
    func inFlightConflictPreservesOverlay(delete: Bool) async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let api = StubSyncAPI()
        let started = SyncEngineTests.ResponseGate()
        let release = SyncEngineTests.ResponseGate()
        let id = UUID()
        _ = try await store.createLocalTag(id: id, name: "sent")
        let sent = try #require(try await store.pendingMutations(for: .userData, limit: 10).first)
        api.pushHandler = { scope, batch in
            let mutation = try #require(batch.first)
            if mutation.mutationID == sent.mutationID {
                await started.open()
                await release.wait()
                return PushBatchResult(scope: scope, results: [
                    MutationResult(mutationID: sent.mutationID, status: .conflict, entityID: id, syncSeq: 20,
                                   serverVersion: .object(["id": .string(id.uuidString.lowercased()), "name": .string("server")])),
                ])
            }
            #expect(batch.count == 1)
            #expect(mutation.baseSeq == 20)
            #expect(mutation.op == (delete ? .delete : .update))
            #expect(try await store.fetchTags().first?.name == (delete ? nil : "new"))
            return PushBatchResult(scope: scope, results: [
                MutationResult(mutationID: mutation.mutationID, status: .applied, entityID: id, syncSeq: 21),
            ])
        }
        let engine = SyncEngine(store: store, api: api)
        let sync = Task { try await engine.pushPending(scope: .userData) }
        await started.wait()
        if delete {
            try await store.deleteLocalTag(id: id)
        } else {
            _ = try await store.renameLocalTag(id: id, name: "new")
        }
        await release.open()
        try await sync.value
        let displaced = try await store.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT payload FROM local_snapshots WHERE entity_type = 'tag'")
        }
        #expect(try displaced.map(GRDBLocalStore.decodePayload)?["name"]?.stringValue == "sent")
        #expect(try await store.pendingMutations(for: .userData, limit: 10).isEmpty)
    }

    @Test("SQLite in-flight pull/rebuild retains pending, dead and deleted overlays", arguments: [false, true])
    func inFlightPullPreservesOverlays(expires: Bool) async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let api = StubSyncAPI()
        let started = SyncEngineTests.ResponseGate()
        let release = SyncEngineTests.ResponseGate()
        let editID = UUID(), deleteID = UUID(), deadDeleteID = UUID(), failedID = UUID()
        for (index, id) in [deleteID, deadDeleteID].enumerated() {
            _ = try await store.createLocalTag(id: id, name: "before\(index)")
        }
        for mutation in try await store.pendingMutations(for: .userData, limit: 10) {
            try await store.markSynced(mutationID: mutation.mutationID, syncSeq: 5)
        }
        _ = try await store.createLocalTag(id: failedID, name: "failed")
        let failed = try #require(try await store.pendingMutations(for: .userData, limit: 10).first)
        try await store.markFailed(mutationID: failed.mutationID)
        try await store.setCursor(10, for: .userData)
        api.pullHandler = { scope, cursor, _ in
            if cursor == 10 {
                await started.open()
                await release.wait()
                if expires { throw SyncError.cursorExpired(minAvailableSeq: 20) }
            }
            return PullPage(scope: scope, changes: [editID, deleteID, deadDeleteID, failedID].map {
                PullChange(syncSeq: 30, entityType: "tags", entityID: $0, op: .upsert,
                           payload: .object(["id": .string($0.uuidString.lowercased()), "name": .string("server")]))
            }, nextCursor: 30, hasMore: false)
        }
        let engine = SyncEngine(store: store, api: api)
        let sync = Task { try await engine.pullLoop(scope: .userData) }
        await started.wait()
        _ = try await store.createLocalTag(id: editID, name: "local")
        try await store.deleteLocalTag(id: deleteID)
        try await store.deleteLocalTag(id: deadDeleteID)
        let deadDelete = try #require(try await store.pendingMutations(for: .userData, limit: 10).first { $0.entityID == deadDeleteID })
        try await store.markFailed(mutationID: deadDelete.mutationID)
        await release.open()
        try await sync.value
        #expect(api.pullCursors == (expires ? [10, 0] : [10]))
        let tags = try await store.fetchTags()
        #expect(Set(tags.map(\.name)) == Set(["local", "failed"]))
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 2)
        #expect(pending.allSatisfy { $0.baseSeq == 30 })
        let dead = try await store.dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT base_seq FROM mutations WHERE status = 'DEAD'").map { $0["base_seq"] as Int64 }
        }
        #expect(dead == [30, 30])
    }

    @Test("SQLite batch conflict and older ack keep remaining state and typed identity")
    func batchConflictAndOlderAcknowledgmentsPreserveState() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        _ = try await store.createLocalTag(id: id, name: "sent", now: Date(timeIntervalSince1970: 1))
        let sent = try #require(try await store.pendingMutations(for: .userData, limit: 10).first)
        _ = try await store.renameLocalTag(id: id, name: "new", now: Date(timeIntervalSince1970: 2))
        let unrelated = Mutation(entityType: "mistake", entityID: id, op: .update, payload: .object(["source": .string("unrelated")]))
        try await store.enqueue(unrelated, scope: .userData)
        let review = Mutation(entityType: "review_log", entityID: id, op: .create, payload: .object([:]))
        try await store.enqueue(review, scope: .reviewData)
        try await store.resolveConflict(mutationID: sent.mutationID, entityType: "tag", entityID: id,
            serverVersion: .object(["name": .string("server")]), syncSeq: 20)
        var pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 2)
        let newer = try #require(pending.first { $0.entityType == "tag" })
        #expect(newer.baseSeq == 20)
        #expect(pending.first { $0.entityType == "mistake" }?.baseSeq == 0)
        #expect(try await store.fetchTags().first?.name == "new")
        try await store.markFailed(mutationID: newer.mutationID)
        _ = try await store.renameLocalTag(id: id, name: "latest", now: Date(timeIntervalSince1970: 3))
        pending = try await store.pendingMutations(for: .userData, limit: 10)
        let last = try #require(pending.first { $0.entityType == "tag" })
        try await store.markSynced(mutationID: last.mutationID, syncSeq: 21)
        let status = try await store.dbQueue.read { db in try String.fetchOne(db, sql: "SELECT sync_status FROM tags") }
        #expect(status == "FAILED")
        try await store.applyChanges([PullChange(syncSeq: 22, entityType: "tag", entityID: id, op: .delete)],
                                     nextCursor: 22, scope: .userData)
        try await store.rebuildScope(.userData)
        #expect(try await store.fetchTags().first?.name == "latest")
        #expect(try await store.cursor(for: .userData) == 0)
        #expect(try await store.pendingMutations(for: .reviewData, limit: 10).count == 1)
        let snapshots = try await store.dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM local_snapshots") }
        #expect(snapshots == 1)
        try await store.clearScope(.userData)
        let remaining = try await store.dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mutations WHERE scope = 'user_data'") }
        #expect(remaining == 0)
    }

    @Test("SQLite server tombstone conflict removes row; older pulls cannot roll back newer rows")
    func serverTombstoneAndMonotonicSequence() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        _ = try await store.createLocalTag(id: id, name: "local")
        let sent = try #require(try await store.pendingMutations(for: .userData, limit: 10).first)
        try await store.resolveConflict(mutationID: sent.mutationID, entityType: "tag", entityID: id,
            serverVersion: .object(["deleted_at": .string("2026-10-28T00:00:00Z")]), syncSeq: 20)
        #expect(try await store.fetchTags().isEmpty)
        try await store.applyChanges([PullChange(syncSeq: 30, entityType: "tag", entityID: id, op: .upsert,
            payload: .object(["id": .string(id.uuidString.lowercased()), "name": .string("new")]))], nextCursor: 30, scope: .userData)
        try await store.applyChanges([PullChange(syncSeq: 10, entityType: "tag", entityID: id, op: .delete)], nextCursor: 30, scope: .userData)
        #expect(try await store.fetchTags().first?.name == "new")
    }

    // MARK: - pull 落库

    @Test("pull 落库：多页变更按序写入 sqlite，游标单事务提交（§5.2）")
    func pullPersistsToSQLite() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        let id1 = UUID()
        let id2 = UUID()
        api.pullHandler = { scope, cursor, _ in
            switch cursor {
            case 0:
                var payload1 = JSONValue.object([:])
                if case .object(var o) = self.makeMistakePayload(stem: "第一题") {
                    o["id"] = .string(id1.uuidString.lowercased())
                    payload1 = .object(o)
                }
                var payload2 = JSONValue.object([:])
                if case .object(var o) = self.makeMistakePayload(stem: "第二题") {
                    o["id"] = .string(id2.uuidString.lowercased())
                    payload2 = .object(o)
                }
                return PullPage(scope: scope, changes: [
                    PullChange(syncSeq: 2, entityType: "mistake", entityID: id2, op: .upsert, payload: payload2),
                    PullChange(syncSeq: 1, entityType: "mistake", entityID: id1, op: .upsert, payload: payload1),
                ], nextCursor: 2, hasMore: true)
            case 2:
                return PullPage(scope: scope, changes: [
                    PullChange(syncSeq: 3, entityType: "mistake", entityID: id1, op: .delete),
                ], nextCursor: 3, hasMore: false)
            default:
                Issue.record("意外游标 \(cursor)")
                return PullPage(scope: scope, changes: [], nextCursor: cursor, hasMore: false)
            }
        }

        try await engine.syncScope(.userData)

        // 游标推进到 3
        #expect(try await store.cursor(for: .userData) == 3)
        // id1 先 upsert 后 delete（同批内有序应用 + 跨页 delete）
        let rowCount = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes")
        }
        #expect(rowCount == 1, "id1 被后续 delete 删除，只剩 id2")
        let remaining = try await store.dbQueue.read { db -> (id: String, payload: String, syncSeq: Int64)? in
            try Row.fetchOne(db, sql: "SELECT id, payload, sync_seq FROM mistakes").map { row in
                (row["id"], row["payload"], row["sync_seq"])
            }
        }
        #expect(remaining?.id == id2.uuidString.lowercased())
        #expect(remaining?.syncSeq == 2)
        #expect(remaining?.payload.contains("第二题") == true)
    }

    @Test("pull 落库：未知 entity_type 忽略，游标照常前进（§10）")
    func pullIgnoresUnknownEntityTypes() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        api.pullHandler = { scope, cursor, _ in
            PullPage(scope: scope, changes: [
                PullChange(syncSeq: 1, entityType: "brand_new_entity", entityID: UUID(), op: .upsert,
                           payload: .object(["foo": .string("bar")])),
            ], nextCursor: 1, hasMore: false)
        }

        try await engine.syncScope(.userData)
        #expect(try await store.cursor(for: .userData) == 1)
    }

    // MARK: - push 队列裁决

    @Test("push 裁决单事务：applied 标 SYNCED / conflict 快照+覆盖 / error 死信（§4.2/§6.3/§9.2）")
    func pushVerdictsPersistAtomically() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        // 先落一条 SYNCED 的本地 mistake（模拟已同步数据）
        let conflictedID = UUID()
        let localPayload: JSONValue = .object([
            "id": .string(conflictedID.uuidString.lowercased()),
            "subject_id": .int(1),
            "content": .object(["stem_text": .string("本地编辑版")]),
        ])
        try await store.applyChanges([
            PullChange(syncSeq: 50, entityType: "mistake", entityID: conflictedID, op: .upsert, payload: localPayload),
        ], nextCursor: 50, scope: .userData)

        let applied = Mutation(entityType: "mistake", entityID: UUID(), op: .create,
                               clientUpdatedAt: Date(), payload: makeMistakePayload(stem: "新错题"))
        let conflicted = Mutation(entityType: "mistake", entityID: conflictedID, op: .update,
                                  clientUpdatedAt: Date(), payload: localPayload)
        let errored = Mutation(entityType: "mistake", entityID: UUID(), op: .create,
                               clientUpdatedAt: Date(), payload: makeMistakePayload(stem: "非法错题"))
        try await store.enqueue(applied, scope: .userData)
        try await store.enqueue(conflicted, scope: .userData)
        try await store.enqueue(errored, scope: .userData)

        let serverVersion: JSONValue = .object([
            "id": .string(conflictedID.uuidString.lowercased()),
            "subject_id": .int(1),
            "content": .object(["stem_text": .string("服务端权威版")]),
        ])
        api.pushHandler = { scope, _ in
            PushBatchResult(scope: scope, results: [
                MutationResult(mutationID: applied.mutationID, status: .applied, entityID: applied.entityID, syncSeq: 101),
                MutationResult(mutationID: conflicted.mutationID, status: .conflict,
                               entityID: conflictedID, syncSeq: 102, serverVersion: serverVersion),
                MutationResult(mutationID: errored.mutationID, status: .error, code: "VALIDATION_FAILED"),
            ])
        }

        try await engine.syncScope(.userData)

        // PENDING 队列清空：101 SYNCED / 102 SYNCED / DEAD
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.isEmpty)
        let statuses = try await store.dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT mutation_id, status, sync_seq FROM mutations")
                .reduce(into: [String: (String, Int64?)]()) { dict, row in
                    let id: String = row["mutation_id"]
                    let status: String = row["status"]
                    let seq: Int64? = row["sync_seq"]
                    dict[id] = (status, seq)
                }
        }
        #expect(statuses[applied.mutationID.uuidString.lowercased()]?.0 == "SYNCED")
        #expect(statuses[applied.mutationID.uuidString.lowercased()]?.1 == 101)
        #expect(statuses[conflicted.mutationID.uuidString.lowercased()]?.0 == "SYNCED")
        #expect(statuses[errored.mutationID.uuidString.lowercased()]?.0 == "DEAD")

        // 冲突：本地被覆盖版本进 local_snapshots，业务表被 server_version 覆盖
        let snapshots = try await store.dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT entity_id, payload, overwritten_by_seq FROM local_snapshots")
                .map { row -> (entityID: String, payload: String, seq: Int64) in
                    (row["entity_id"], row["payload"], row["overwritten_by_seq"])
                }
        }
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.entityID == conflictedID.uuidString.lowercased())
        #expect(snapshots.first?.payload.contains("本地编辑版") == true, "快照保留被覆盖的本地版本")
        #expect(snapshots.first?.seq == 102)

        let overwritten = try await store.dbQueue.read { db -> (payload: String, status: String, seq: Int64)? in
            try Row.fetchOne(db, sql: "SELECT payload, sync_status, sync_seq FROM mistakes WHERE id = ?",
                             arguments: [conflictedID.uuidString.lowercased()]).map { row in
                (row["payload"], row["sync_status"], row["sync_seq"])
            }
        }
        #expect(overwritten?.payload.contains("服务端权威版") == true)
        #expect(overwritten?.status == "SYNCED")
        #expect(overwritten?.seq == 102)
    }

    // MARK: - 410 清库重建

    @Test("410 重建：清空 scope 业务表 → 游标归 0 → 全量重拉落库（§8.2）")
    func cursorExpiredRebuildsFromScratch() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        // 历史数据 + 旧游标
        let staleID = UUID()
        var stalePayload: JSONValue = .object([:])
        if case .object(var o) = makeMistakePayload(stem: "过期数据") {
            o["id"] = .string(staleID.uuidString.lowercased())
            stalePayload = .object(o)
        }
        try await store.applyChanges([
            PullChange(syncSeq: 500, entityType: "mistake", entityID: staleID, op: .upsert, payload: stalePayload),
        ], nextCursor: 500, scope: .userData)

        let freshID = UUID()
        api.pullHandler = { scope, cursor, _ in
            if cursor == 500 {
                throw SyncError.cursorExpired(minAvailableSeq: 88420)
            }
            var freshPayload: JSONValue = .object([:])
            if case .object(var o) = self.makeMistakePayload(stem: "重建数据") {
                o["id"] = .string(freshID.uuidString.lowercased())
                freshPayload = .object(o)
            }
            return PullPage(scope: scope, changes: [
                PullChange(syncSeq: 88421, entityType: "mistake", entityID: freshID, op: .upsert, payload: freshPayload),
            ], nextCursor: 88421, hasMore: false)
        }

        try await engine.syncScope(.userData)

        #expect(api.pullCursors == [500, 0], "过期后从 0 全量重拉")
        #expect(try await store.cursor(for: .userData) == 88421)
        let rows = try await store.dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, payload FROM mistakes")
                .map { row -> (id: String, payload: String) in (row["id"], row["payload"]) }
        }
        #expect(rows.count == 1, "旧数据已清，仅重建后的一行")
        #expect(rows.first?.id == freshID.uuidString.lowercased())
    }

    // MARK: - 读路径与本地复习

    @Test("本地复习评分：plan 回写 + review_log 落 PENDING + mutation 入队（单事务）")
    func recordLocalReviewWritesThrough() async throws {
        let store = try GRDBLocalStore.makeInMemory()

        let mistakeID = UUID()
        let planID = UUID()
        var mistakePayload: JSONValue = .object([:])
        if case .object(var o) = makeMistakePayload(stem: "复习题") {
            o["id"] = .string(mistakeID.uuidString.lowercased())
            mistakePayload = .object(o)
        }
        let planPayload: JSONValue = .object([
            "id": .string(planID.uuidString.lowercased()),
            "mistake_id": .string(mistakeID.uuidString.lowercased()),
            "next_review_at": .string("2026-10-01T00:00:00Z"),
            "interval_days": .number(1.0),
            "ease_factor": .number(2.5),
            "review_count": .int(0),
            "lapse_count": .int(0),
            "consecutive_remembered": .int(0),
            "mastery": .string("UNMASTERED"),
        ])
        try await store.applyChanges([
            PullChange(syncSeq: 1, entityType: "mistake", entityID: mistakeID, op: .upsert, payload: mistakePayload),
        ], nextCursor: 1, scope: .userData)
        try await store.applyChanges([
            PullChange(syncSeq: 2, entityType: "review_plans", entityID: planID, op: .upsert, payload: planPayload),
        ], nextCursor: 2, scope: .reviewData)

        // 到期队列能读出 plan + mistake
        let queue = try await store.fetchDueReviewItems(now: Date())
        #expect(queue.count == 1)
        #expect(queue[0].plan.id == planID)
        #expect(queue[0].mistake.id == mistakeID)

        // 评分：REMEMBERED → interval 2.5，review_count 1，mastery REVIEWING
        let state = try await store.recordLocalReview(planID: planID, mistakeID: mistakeID, grade: .remembered)
        #expect(state.intervalDays == 2.5)
        #expect(state.reviewCount == 1)
        #expect(state.mastery == .reviewing)

        // review_log 落库 PENDING + mutation 入队
        let logStatuses = try await store.dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT sync_status FROM review_logs")
        }
        #expect(logStatuses == ["PENDING"])
        let pending = try await store.pendingMutations(for: .reviewData, limit: 10)
        #expect(pending.count == 1)
        #expect(pending[0].entityType == "review_logs")
        #expect(pending[0].op == .create)

        // plan 已回写新状态（本地即时反馈）
        let planText = try await store.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT payload FROM review_plans WHERE id = ?",
                                arguments: [planID.uuidString.lowercased()])
        }
        #expect(planText?.contains("\"review_count\":1") == true)
    }

    // MARK: - 录入（createLocalMistake，离线优先）

    @Test("录入落库单事务：mistakes PENDING + mutation 入队（payload 对齐 mistakePayload）")
    func createLocalMistakeWritesThrough() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let mistake = try await store.createLocalMistake(
            id: id, subjectID: 1, imageObjectKeys: ["user-1/2026-10/abc.jpg"],
            difficulty: 3, kpIDs: [11, 12], now: now
        )

        // 返回的本地模型：ocr_status NONE / mastery UNMASTERED / content.images 带 objectKey
        #expect(mistake.id == id)
        #expect(mistake.ocrStatus == OCRStatus.none)
        #expect(mistake.mastery == .unmastered)
        #expect(mistake.source == "capture")
        #expect(mistake.content.stemText == "")
        #expect(mistake.content.images == ["user-1/2026-10/abc.jpg"])

        // mistakes 行：sync_status PENDING + 索引列 subject_id 提取
        let row = try await store.dbQueue.read { db -> (status: String, subjectID: Int64?, payload: String)? in
            try Row.fetchOne(db, sql: "SELECT sync_status, subject_id, payload FROM mistakes WHERE id = ?",
                             arguments: [id.uuidString.lowercased()]).map { row in
                (row["sync_status"], row["subject_id"], row["payload"])
            }
        }
        #expect(row?.status == "PENDING")
        #expect(row?.subjectID == 1)
        // payload 落库格式断言（JSONEncoder 默认把 "/" 转义为 "\/"，按 JSONValue 解码后断言）
        let storedPayload = try GRDBLocalStore.decodePayload(try #require(row?.payload))
        #expect(storedPayload["ocr_status"] == .string("NONE"))
        #expect(storedPayload["mastery"] == .string("UNMASTERED"))
        #expect(storedPayload["content"]?["images"] == .array([.string("user-1/2026-10/abc.jpg")]))

        // mutation 入队：scope=user_data, entity_type="mistake", op=create，全量字段 JSON
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 1)
        let mutation = try #require(pending.first)
        #expect(mutation.entityType == "mistake")
        #expect(mutation.entityID == id)
        #expect(mutation.op == .create)
        let payload = try #require(mutation.payload)
        #expect(payload["subject_id"] == .int(1))
        #expect(payload["source"] == .string("capture"))
        #expect(payload["difficulty"] == .int(3))
        #expect(payload["kp_ids"] == .array([.int(11), .int(12)]))
        #expect(payload["tag_ids"] == .array([]))
        #expect(payload["content"]?["stem_text"] == .string(""))
        #expect(payload["content"]?["images"] == .array([.string("user-1/2026-10/abc.jpg")]))
    }

    @Test("录入幂等：同 id 重复调用不重复插入/入队，返回现有记录")
    func createLocalMistakeIdempotent() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()

        let first = try await store.createLocalMistake(
            id: id, subjectID: 1, imageObjectKeys: ["user-1/2026-10/a.jpg"])
        let second = try await store.createLocalMistake(
            id: id, subjectID: 2, imageObjectKeys: ["user-1/2026-10/b.jpg"])

        #expect(second.id == first.id)
        #expect(second.content.images == ["user-1/2026-10/a.jpg"], "重复调用返回首次落库的记录")

        let counts = try await store.dbQueue.read { db -> (mistakes: Int, mutations: Int) in
            let m = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mistakes") ?? 0
            let q = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mutations") ?? 0
            return (m, q)
        }
        #expect(counts.mistakes == 1)
        #expect(counts.mutations == 1, "幂等命中不重复入队")
    }

    @Test("OCR 确认回写：content/ocr_status 更新 + 标 SYNCED，不动 PENDING 队列")
    func applyConfirmedMistakeMarksSynced() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let created = try await store.createLocalMistake(
            subjectID: 1, imageObjectKeys: ["user-1/2026-10/abc.jpg"])

        var confirmed = created
        confirmed.ocrStatus = .done
        confirmed.content.stemText = "识别出的题干"
        confirmed.kpIDs = [11]
        try await store.applyConfirmedMistake(confirmed)

        let reloaded = try await store.fetchMistake(id: created.id)
        #expect(reloaded?.ocrStatus == .done)
        #expect(reloaded?.content.stemText == "识别出的题干")
        #expect(reloaded?.kpIDs == [11])

        let status = try await store.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT sync_status FROM mistakes WHERE id = ?",
                                arguments: [created.id.uuidString.lowercased()])
        }
        #expect(status == "SYNCED")

        // confirm 是在线动作非本地编辑：create mutation 仍在 PENDING 队列等上行
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 1)
        #expect(pending.first?.op == .create)
    }

    @Test("OCR 重复确认：删除候选及创建队列，保留既有错题")
    func applyDuplicateOcrConfirmationDiscardsCandidate() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let existing = try await store.createLocalMistake(
            subjectID: 1, imageObjectKeys: ["user-1/2026-10/existing.jpg"])
        let candidate = try await store.createLocalMistake(
            subjectID: 1, imageObjectKeys: ["user-1/2026-10/candidate.jpg"])
        var confirmed = existing
        confirmed.ocrStatus = .done
        confirmed.content.stemText = "既有题干"

        try await store.applyDuplicateOcrConfirmation(confirmed, candidateID: candidate.id)

        let discarded = try await store.fetchMistake(id: candidate.id)
        let retained = try await store.fetchMistake(id: existing.id)
        #expect(discarded == nil)
        #expect(retained?.content.stemText == "既有题干")
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 1)
        #expect(pending.first?.entityID == existing.id)
    }

    @Test("同步重复创建：候选及后续 mutation 清空，服务端既有实体落库")
    func resolveDuplicateCreate() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let existing = try await store.createLocalMistake(
            subjectID: 1, imageObjectKeys: ["user-1/2026-10/existing.jpg"])
        let initialPending = try await store.pendingMutations(for: .userData, limit: 10)
        let existingMutation = try #require(initialPending.first { $0.entityID == existing.id })
        try await store.markSynced(mutationID: existingMutation.mutationID, syncSeq: 5)
        let candidate = try await store.createLocalMistake(
            subjectID: 1, imageObjectKeys: ["user-1/2026-10/candidate.jpg"])
        let serverVersion: JSONValue = .object([
            "id": .string(existing.id.uuidString.lowercased()),
            "subject_id": .number(1),
            "content": .object(["stem_text": .string("服务端既有题干")]),
        ])

        try await store.resolveDuplicate(
            entityType: "mistake", discardedEntityID: candidate.id,
            existingEntityID: existing.id, serverVersion: serverVersion, syncSeq: 8)

        let discarded = try await store.fetchMistake(id: candidate.id)
        let retained = try await store.fetchMistake(id: existing.id)
        #expect(discarded == nil)
        #expect(retained?.content.stemText == "服务端既有题干")
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.isEmpty)
    }

    // MARK: - 损坏行处理

    @Test("pendingMutations：非法 UUID 行抛错（不静默换随机幂等键，防错绑裁决）")
    func pendingMutationsThrowsOnCorruptedUUID() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        try await store.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO mutations
                    (mutation_id, scope, entity_type, entity_id, op, base_seq, client_updated_at, payload, status)
                VALUES ('not-a-uuid', 'user_data', 'mistake', 'also-bad', 'create', 0,
                        '2026-10-01T00:00:00Z', NULL, 'PENDING')
                """)
        }

        await #expect(throws: DatabaseError.self) {
            _ = try await store.pendingMutations(for: .userData, limit: 10)
        }
    }

    @Test("fetchMistakes：单行 payload 损坏跳过（§10 宽松），不拖垮整个列表")
    func fetchMistakesSkipsCorruptedRow() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let good = try await store.createLocalMistake(
            subjectID: 1, imageObjectKeys: ["user-1/2026-10/good.jpg"])
        // 直接写一行坏 payload（模拟中途写库中断/版本漂移）
        try await store.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO mistakes (id, subject_id, payload, sync_status, sync_seq, deleted)
                VALUES (?, 1, 'not-json', 'SYNCED', 1, 0)
                """, arguments: [UUID().uuidString.lowercased()])
        }

        let mistakes = try await store.fetchMistakes()
        #expect(mistakes.count == 1, "坏行跳过，好行保留")
        #expect(mistakes.first?.id == good.id)
    }

    @Test("fetchKnowledgeTree：parent_id 环不无限递归，环节点提为顶级（§10 不丢数据）")
    func knowledgeTreeSurvivesParentCycle() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        try await store.applyChanges([
            PullChange(syncSeq: 1, entityType: "subject", entityIDText: "1", op: .upsert,
                       payload: .object(["id": .int(1), "name": .string("数学")])),
            // 10 ↔ 11 互为父节点（下行数据异常）
            PullChange(syncSeq: 2, entityType: "knowledge_point", entityIDText: "10", op: .upsert,
                       payload: .object(["id": .int(10), "subject_id": .int(1), "parent_id": .int(11),
                                         "name": .string("环节点A")])),
            PullChange(syncSeq: 3, entityType: "knowledge_point", entityIDText: "11", op: .upsert,
                       payload: .object(["id": .int(11), "subject_id": .int(1), "parent_id": .int(10),
                                         "name": .string("环节点B")])),
            PullChange(syncSeq: 4, entityType: "knowledge_point", entityIDText: "12", op: .upsert,
                       payload: .object(["id": .int(12), "subject_id": .int(1),
                                         "name": .string("正常顶级")])),
        ], nextCursor: 4, scope: .catalog)

        let tree = try await store.fetchKnowledgeTree()
        let subject = try #require(tree.first)
        // 全部 3 个点都在树里（环节点被提为顶级，12 正常顶级）
        func allIDs(_ nodes: [KnowledgeNode]) -> Set<Int64> {
            nodes.reduce(into: Set<Int64>()) { acc, node in
                acc.insert(node.point.id)
                acc.formUnion(allIDs(node.children))
            }
        }
        #expect(allIDs(subject.roots) == [10, 11, 12], "环不丢数据也不死循环")
    }
}
