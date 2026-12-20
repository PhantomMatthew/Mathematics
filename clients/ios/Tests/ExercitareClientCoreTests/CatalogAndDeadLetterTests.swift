import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

/// catalog 域本地存储 + 死信处理的用例：
/// - catalog 下行落库/清理（§5.3/§7/§8.2）：subjects / knowledge_points / knowledge_edges，
///   整数 entity_id 按 TEXT 落库（对齐 Android SqlDelight catalog.sq），不硬转 UUID 丢数据
/// - 死信（§9.2）：markFailed → 列表可见；retry → 回 PENDING；discard → 删除并归 SYNCED
struct CatalogAndDeadLetterTests {
    @Test("学科校验使用真实目录：英语优先、数学兼容，空目录/删除学科/跨学科知识点被拒绝")
    func validatesConfiguredSubjects() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        await #expect(throws: CatalogSelectionError.self) {
            try await store.validateCatalogSelection(subjectID: 1)
        }
        try await store.applyChanges([
            PullChange(syncSeq: 1, entityType: "subject", entityIDText: "42", op: .upsert,
                       payload: .object(["id": .int(42), "name": .string("英语"), "sort_order": .int(0)])),
            PullChange(syncSeq: 2, entityType: "subject", entityIDText: "1", op: .upsert,
                       payload: .object(["id": .int(1), "name": .string("数学"), "sort_order": .int(1)])),
            PullChange(syncSeq: 3, entityType: "knowledge_point", entityIDText: "77", op: .upsert,
                       payload: .object(["id": .int(77), "subject_id": .int(42), "name": .string("语法")])),
        ], nextCursor: 3, scope: .catalog)
        #expect(try await store.fetchSubjects().map(\.id) == [42, 1])
        try await store.validateCatalogSelection(subjectID: 42, kpIDs: [77])
        try await store.validateCatalogSelection(subjectID: 1)
        await #expect(throws: CatalogSelectionError.self) {
            try await store.validateCatalogSelection(subjectID: 1, kpIDs: [77])
        }
        try await store.applyChanges([
            PullChange(syncSeq: 4, entityType: "subject", entityIDText: "42", op: .delete),
        ], nextCursor: 4, scope: .catalog)
        await #expect(throws: CatalogSelectionError.self) {
            try await store.validateCatalogSelection(subjectID: 42)
        }
        #expect(try await store.pendingMutations(for: .userData, limit: 10).isEmpty)
    }

    // MARK: - catalog 下行应用

    @Test("catalog 落库：整数 entity_id 宽松解码 + 三表路由 + 读路径解码为树（§5.3/§7/§10）")
    func catalogChangesPersistAndReadBack() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let decoder = JSONCoding.makeDecoder()

        // entity_id 为 JSON 整数（knowledge_point id 是 BIGINT）——硬转 UUID 会丢数据
        let subjectChange = try decoder.decode(PullChange.self, from: Data("""
            {"sync_seq": 1, "entity_type": "subject", "entity_id": 1, "op": "upsert",
             "payload": {"id": 1, "name": "数学", "sort_order": 0}}
            """.utf8))
        #expect(subjectChange.entityID == nil, "整数 id 不是 UUID")
        #expect(subjectChange.entityIDText == "1")

        // entity_id 为 UUID 字符串（user_data 常规路径）仍正常解析
        let uuidChange = try decoder.decode(PullChange.self, from: Data("""
            {"sync_seq": 1, "entity_type": "mistake",
             "entity_id": "7c9e6679-742b-4c5a-8f3e-9e5d0f0a1b2c", "op": "delete"}
            """.utf8))
        #expect(uuidChange.entityID?.uuidString.lowercased() == "7c9e6679-742b-4c5a-8f3e-9e5d0f0a1b2c")

        // 单复数 entity_type 两种写法都路由（对齐既有注释约定）
        try await store.applyChanges([
            subjectChange,
            PullChange(syncSeq: 2, entityType: "knowledge_points", entityIDText: "10", op: .upsert,
                       payload: .object(["id": .int(10), "subject_id": .int(1), "name": .string("一元二次方程"),
                                         "level": .int(1), "sort_order": .int(1)])),
            PullChange(syncSeq: 3, entityType: "knowledge_point", entityIDText: "11", op: .upsert,
                       payload: .object(["id": .int(11), "subject_id": .int(1), "parent_id": .int(10),
                                         "name": .string("求根公式"), "level": .int(3), "sort_order": .int(1)])),
            // 父节点缺失的孤儿点挂到顶级（宽松兜底不丢数据）
            PullChange(syncSeq: 4, entityType: "knowledge_point", entityIDText: "99", op: .upsert,
                       payload: .object(["id": .int(99), "subject_id": .int(1), "parent_id": .int(9999),
                                         "name": .string("孤儿点"), "level": .int(3)])),
            PullChange(syncSeq: 5, entityType: "knowledge_edge", entityIDText: "100", op: .upsert,
                       payload: .object(["id": .int(100), "from_kp": .int(11), "to_kp": .int(10),
                                         "type": .string("PREREQUISITE"), "weight": .number(1.0)])),
        ], nextCursor: 5, scope: .catalog)

        #expect(try await store.cursor(for: .catalog) == 5)

        // 索引列从 payload 提取
        let kpRow = try await store.dbQueue.read { db -> (id: String, subjectID: Int64?, parentID: Int64?)? in
            try Row.fetchOne(db, sql: "SELECT id, subject_id, parent_id FROM knowledge_points WHERE id = '11'")
                .map { ($0["id"], $0["subject_id"], $0["parent_id"]) }
        }
        #expect(kpRow?.subjectID == 1)
        #expect(kpRow?.parentID == 10)
        let edgeRow = try await store.dbQueue.read { db -> (fromKp: Int64?, toKp: Int64?)? in
            try Row.fetchOne(db, sql: "SELECT from_kp, to_kp FROM knowledge_edges WHERE id = '100'")
                .map { ($0["from_kp"], $0["to_kp"]) }
        }
        #expect(edgeRow?.fromKp == 11)
        #expect(edgeRow?.toKp == 10)

        // 读路径：学科 + 树结构
        let subjects = try await store.fetchSubjects()
        #expect(subjects.map(\.name) == ["数学"])
        let forest = try await store.fetchKnowledgeTree()
        #expect(forest.count == 1)
        let tree = try #require(forest.first)
        #expect(tree.roots.map(\.point.id) == [10, 99], "孤儿点挂顶级")
        let chapter = try #require(tree.roots.first)
        #expect(chapter.children.map(\.point.name) == ["求根公式"])

        // delete 下行按 TEXT id 生效
        try await store.applyChanges([
            PullChange(syncSeq: 6, entityType: "knowledge_point", entityIDText: "99", op: .delete),
        ], nextCursor: 6, scope: .catalog)
        let kpCount = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM knowledge_points")
        }
        #expect(kpCount == 2)
    }

    @Test("catalog 染色统计：mistakes 的 kp_ids + mastery 本地聚合（§9.3 断网可用）")
    func overlayStatsFromLocalMistakes() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        func mistake(_ id: UUID, kpIDs: [Int64], mastery: String) -> PullChange {
            PullChange(syncSeq: 1, entityType: "mistake", entityID: id, op: .upsert,
                       payload: .object([
                           "id": .string(id.uuidString.lowercased()),
                           "subject_id": .int(1),
                           "kp_ids": .array(kpIDs.map { .int($0) }),
                           "mastery": .string(mastery),
                       ]))
        }
        try await store.applyChanges([
            mistake(UUID(), kpIDs: [10, 11], mastery: "UNMASTERED"),
            mistake(UUID(), kpIDs: [10], mastery: "MASTERED"),
        ], nextCursor: 2, scope: .userData)

        let stats = try await store.fetchKnowledgeOverlayStats()
        #expect(stats[10] == KnowledgeOverlayStat(mistakeCount: 2, unmasteredCount: 1))
        #expect(stats[10]?.status == .weak)
        #expect(stats[11] == KnowledgeOverlayStat(mistakeCount: 1, unmasteredCount: 1))
        #expect(stats[999] == nil)
    }

    // MARK: - catalog 清理（§8.2 游标失效重建）

    @Test("clearScope(.catalog)：清空三表 + 游标归 0，不动 user_data（§8.2）")
    func clearCatalogScope() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        try await store.applyChanges([
            PullChange(syncSeq: 1, entityType: "subject", entityIDText: "1", op: .upsert,
                       payload: .object(["id": .int(1), "name": .string("数学")])),
            PullChange(syncSeq: 2, entityType: "knowledge_point", entityIDText: "10", op: .upsert,
                       payload: .object(["id": .int(10), "subject_id": .int(1), "name": .string("函数")])),
            PullChange(syncSeq: 3, entityType: "knowledge_edge", entityIDText: "100", op: .upsert,
                       payload: .object(["id": .int(100), "from_kp": .int(10), "to_kp": .int(10)])),
        ], nextCursor: 3, scope: .catalog)
        let mistakeID = UUID()
        try await store.applyChanges([
            PullChange(syncSeq: 1, entityType: "mistake", entityID: mistakeID, op: .upsert,
                       payload: .object(["id": .string(mistakeID.uuidString.lowercased()),
                                         "subject_id": .int(1),
                                         "content": .object(["stem_text": .string("错题")] )])),
        ], nextCursor: 1, scope: .userData)

        try await store.clearScope(.catalog)

        #expect(try await store.cursor(for: .catalog) == 0)
        #expect(try await store.fetchSubjects().isEmpty)
        #expect(try await store.fetchKnowledgeTree().isEmpty)
        let edgeCount = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM knowledge_edges")
        }
        #expect(edgeCount == 0)
        // user_data 不受影响
        #expect(try await store.fetchMistakes().count == 1)
        #expect(try await store.cursor(for: .userData) == 1)
    }

    // MARK: - 死信（§9.2）

    @Test("死信闭环：markFailed 可见 → retry 回 PENDING → discard 删除并归 SYNCED（§9.2）")
    func deadMutationRetryAndDiscard() async throws {
        let store = try GRDBLocalStore.makeInMemory()

        // 业务实体先落库（SYNCED），再入队两条 update
        let retryID = UUID()
        let discardID = UUID()
        try await store.applyChanges([
            PullChange(syncSeq: 1, entityType: "mistake", entityID: retryID, op: .upsert,
                       payload: .object(["id": .string(retryID.uuidString.lowercased()), "subject_id": .int(1)])),
            PullChange(syncSeq: 2, entityType: "mistake", entityID: discardID, op: .upsert,
                       payload: .object(["id": .string(discardID.uuidString.lowercased()), "subject_id": .int(1)])),
        ], nextCursor: 2, scope: .userData)
        let retryMutation = Mutation(entityType: "mistake", entityID: retryID, op: .update)
        let discardMutation = Mutation(entityType: "mistake", entityID: discardID, op: .update)
        try await store.enqueue(retryMutation, scope: .userData)
        try await store.enqueue(discardMutation, scope: .userData)

        // push 返回 error → FAILED 死信
        try await store.markFailed(mutationID: retryMutation.mutationID)
        try await store.markFailed(mutationID: discardMutation.mutationID)

        let dead = try await store.fetchDeadMutations()
        #expect(dead.count == 2)
        #expect(dead.map(\.mutationID).contains(retryMutation.mutationID))
        let deadEntry = try #require(dead.first { $0.mutationID == retryMutation.mutationID })
        #expect(deadEntry.scope == .userData)
        #expect(deadEntry.entityType == "mistake")
        #expect(deadEntry.entityID == retryID.uuidString.lowercased())
        #expect(deadEntry.op == .update)
        // 死信不在 PENDING 队列里
        #expect(try await store.pendingMutations(for: .userData, limit: 10).isEmpty)

        // 重试：mutation DEAD→PENDING，业务实体 FAILED→PENDING
        try await store.retryDeadMutation(mutationID: retryMutation.mutationID)
        #expect(try await store.fetchDeadMutations().map(\.mutationID) == [discardMutation.mutationID])
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.map(\.mutationID) == [retryMutation.mutationID])
        let retryStatus = try await store.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT sync_status FROM mistakes WHERE id = ?",
                                arguments: [retryID.uuidString.lowercased()])
        }
        #expect(retryStatus == "PENDING")

        // 丢弃：队列条目删除，业务实体归 SYNCED（放弃上行，分歧由后续下行收敛，§6）
        try await store.discardDeadMutation(mutationID: discardMutation.mutationID)
        #expect(try await store.fetchDeadMutations().isEmpty)
        let mutationRows = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM mutations WHERE mutation_id = ?",
                             arguments: [discardMutation.mutationID.uuidString.lowercased()])
        }
        #expect(mutationRows == 0)
        let discardStatus = try await store.dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT sync_status FROM mistakes WHERE id = ?",
                                arguments: [discardID.uuidString.lowercased()])
        }
        #expect(discardStatus == "SYNCED")
    }
}
