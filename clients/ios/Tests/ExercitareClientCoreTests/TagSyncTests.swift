import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

/// 自由标签用例：syncSchemaV4 tags 表 + 「tag」实体同步映射（下行落库 / 上行 mutation）、
/// CRUD 落库与队列、系统预置只读兜底、按标签筛选错题、编辑带 tag_ids 上行。
/// 上行 payload 对齐 services/mistake 的 tagPayload {name, type, sort_order}（§4.1）。
struct TagSyncTests {

    /// 模拟服务端下行的 tags 行 JSON（PullTagChanges SELECT * 直接 marshal：
    /// 含 user_id（null = 系统预置）/type/sort_order/sync_seq 等行字段，§5.2 op=upsert）
    private func tagChange(
        seq: Int64, id: UUID, name: String, sortOrder: Int, system: Bool
    ) -> PullChange {
        PullChange(
            syncSeq: seq, entityType: "tag", entityID: id, op: .upsert,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            payload: .object([
                "id": .string(id.uuidString.lowercased()),
                "user_id": system ? .null : .string(UUID().uuidString.lowercased()),
                "name": .string(name),
                "type": .string(system ? "CAUSE" : "CUSTOM"),
                "sort_order": .int(Int64(sortOrder)),
            ])
        )
    }

    private func seedMistake(_ store: GRDBLocalStore, seq: Int64, id: UUID, tagIDs: [UUID]) async throws {
        try await store.applyChanges([
            PullChange(syncSeq: seq, entityType: "mistake", entityID: id, op: .upsert,
                       payload: .object([
                           "id": .string(id.uuidString.lowercased()),
                           "subject_id": .int(1),
                           "content": .object(["stem_text": .string("题 \(id.uuidString.prefix(4))")]),
                           "tag_ids": .array(tagIDs.map { .string($0.uuidString.lowercased()) }),
                       ])),
        ], nextCursor: seq, scope: .userData)
    }

    @Test("下行：tag 变更落库，fetchTags 按 sort_order+name 排序；user_id null 识别为系统预置")
    func pullTagsUpsertAndSort() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let systemID = UUID()
        let customID = UUID()
        // 故意乱序下发：自定义 sort_order=0 应排在系统 sort_order=1 之前
        try await store.applyChanges([
            tagChange(seq: 10, id: systemID, name: "粗心大意", sortOrder: 1, system: true),
            tagChange(seq: 11, id: customID, name: "期中复习", sortOrder: 0, system: false),
        ], nextCursor: 11, scope: .userData)

        let tags = try await store.fetchTags()
        #expect(tags.map(\.id) == [customID, systemID])
        #expect(tags[0].name == "期中复习")
        #expect(tags[0].isSystem == false)
        #expect(tags[0].type == "CUSTOM")
        #expect(tags[1].isSystem == true)

        // 索引列从 payload 提取（排序由 SQL 的 sort_order/name 列承担）
        let columns = try await store.dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT name, sort_order, sync_seq, sync_status FROM tags WHERE id = ?",
                             arguments: [systemID.uuidString.lowercased()])
        }
        #expect(columns?["name"] == "粗心大意")
        #expect(columns?["sort_order"] == 1)
        #expect(columns?["sync_seq"] == 10)
        #expect(columns?["sync_status"] == "SYNCED")
    }

    @Test("下行：entity_type 复数写法 \"tags\" 同样路由（§10 宽松）")
    func pullTagsPluralAlias() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        let change = PullChange(syncSeq: 1, entityType: "tags", entityID: id, op: .upsert,
                                payload: .object([
                                    "id": .string(id.uuidString.lowercased()),
                                    "user_id": .null,
                                    "name": .string("概念不清"),
                                    "sort_order": .int(0),
                                ]))
        try await store.applyChanges([change], nextCursor: 1, scope: .userData)
        let tags = try await store.fetchTags()
        #expect(tags.count == 1)
        #expect(tags[0].isSystem == true)
    }

    @Test("新建：本地落库 PENDING + op=create mutation 入队（payload 对齐 tagPayload；sort_order 取最大+1）")
    func createLocalTagEnqueuesCreate() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        try await store.applyChanges([
            tagChange(seq: 7, id: UUID(), name: "粗心大意", sortOrder: 3, system: true),
        ], nextCursor: 7, scope: .userData)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let tag = try await store.createLocalTag(name: "  计算失误  ", now: now)
        // 首尾空白去掉；排到既有最大 sort_order(3) 之后
        #expect(tag.name == "计算失误")
        #expect(tag.sortOrder == 4)
        #expect(tag.isSystem == false)

        let row = try await store.dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT sync_status, name FROM tags WHERE id = ?",
                             arguments: [tag.id.uuidString.lowercased()])
        }
        #expect(row?["sync_status"] == "PENDING")
        #expect(row?["name"] == "计算失误")

        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 1)
        let mutation = try #require(pending.first)
        #expect(mutation.entityType == "tag")
        #expect(mutation.entityID == tag.id)
        #expect(mutation.op == .create)
        #expect(mutation.baseSeq == 0)
        let payload = try #require(mutation.payload)
        #expect(payload == .object([
            "name": .string("计算失误"),
            "type": .string("CUSTOM"),
            "sort_order": .int(4),
        ]))
    }

    @Test("新建：名称非法（空 / 超 20 字符 / 控制字符）直接拒绝，不产生队列垃圾")
    func createLocalTagValidatesName() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        await #expect(throws: TagRules.Violation.nameInvalid) {
            try await store.createLocalTag(name: "   ")
        }
        await #expect(throws: TagRules.Violation.nameInvalid) {
            try await store.createLocalTag(name: String(repeating: "长", count: 21))
        }
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.isEmpty)
        #expect(try await store.fetchTags().isEmpty)
    }

    @Test("重命名：payload 回写 + sync_status PENDING + op=update 入队（base_seq 取本地已知 seq）")
    func renameLocalTagEnqueuesUpdate() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await store.applyChanges([
            tagChange(seq: 42, id: id, name: "旧名字", sortOrder: 2, system: false),
        ], nextCursor: 42, scope: .userData)

        let renamed = try await store.renameLocalTag(id: id, name: "新名字")
        #expect(renamed.name == "新名字")
        #expect(renamed.sortOrder == 2)

        let row = try await store.dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT sync_status, name FROM tags WHERE id = ?",
                             arguments: [id.uuidString.lowercased()])
        }
        #expect(row?["sync_status"] == "PENDING")
        #expect(row?["name"] == "新名字")
        // 重读即时反映（本地库 SSOT）
        #expect(try await store.fetchTags().first?.name == "新名字")

        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 1)
        let mutation = try #require(pending.first)
        #expect(mutation.op == .update)
        #expect(mutation.baseSeq == 42)
        let payload = try #require(mutation.payload)
        #expect(payload == .object([
            "name": .string("新名字"),
            "type": .string("CUSTOM"),
            "sort_order": .int(2),
        ]))
    }

    @Test("删除：本地行删除 + op=delete mutation 入队（无 payload，服务端软删记 tombstone）")
    func deleteLocalTagEnqueuesDelete() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await store.applyChanges([
            tagChange(seq: 9, id: id, name: "待删除", sortOrder: 0, system: false),
        ], nextCursor: 9, scope: .userData)

        try await store.deleteLocalTag(id: id)
        #expect(try await store.fetchTags().isEmpty)

        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 1)
        let mutation = try #require(pending.first)
        #expect(mutation.entityType == "tag")
        #expect(mutation.entityID == id)
        #expect(mutation.op == .delete)
        #expect(mutation.baseSeq == 9)
        #expect(mutation.payload == nil)
    }

    @Test("系统预置标签（user_id null 下行）：重命名/删除被拒，本地行与队列不受影响")
    func systemTagReadOnly() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await store.applyChanges([
            tagChange(seq: 5, id: id, name: "粗心大意", sortOrder: 0, system: true),
        ], nextCursor: 5, scope: .userData)

        await #expect(throws: TagRules.Violation.readonly) {
            try await store.renameLocalTag(id: id, name: "改名")
        }
        await #expect(throws: TagRules.Violation.readonly) {
            try await store.deleteLocalTag(id: id)
        }
        let tags = try await store.fetchTags()
        #expect(tags.count == 1)
        #expect(tags[0].name == "粗心大意")
        #expect(tags[0].isSystem == true)
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.isEmpty)
    }

    @Test("上行闭环：create mutation markSynced 后 tags 行转 SYNCED 并记录 sync_seq（双向映射）")
    func tagMarkSyncedUpdatesRow() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let tag = try await store.createLocalTag(name: "上行闭环")
        let mutation = try #require(
            await store.pendingMutations(for: .userData, limit: 10).first
        )
        try await store.markSynced(mutationID: mutation.mutationID, syncSeq: 55)

        let row = try await store.dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT sync_status, sync_seq FROM tags WHERE id = ?",
                             arguments: [tag.id.uuidString.lowercased()])
        }
        #expect(row?["sync_status"] == "SYNCED")
        #expect(row?["sync_seq"] == 55)
        // 死信路径同样路由到 tags 表
        let tag2 = try await store.createLocalTag(name: "死信标签")
        let mutation2 = try #require(
            await store.pendingMutations(for: .userData, limit: 10).first
        )
        try await store.markFailed(mutationID: mutation2.mutationID)
        let row2 = try await store.dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT sync_status FROM tags WHERE id = ?",
                             arguments: [tag2.id.uuidString.lowercased()])
        }
        #expect(row2?["sync_status"] == "FAILED")
    }

    @Test("筛选：fetchMistakes(tagID:) 按 payload 的 tag_ids 本地过滤（json_each 匹配）")
    func fetchMistakesFilteredByTag() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let tagA = UUID()
        let tagB = UUID()
        let m1 = UUID()
        let m2 = UUID()
        let m3 = UUID()
        try await seedMistake(store, seq: 1, id: m1, tagIDs: [tagA])
        try await seedMistake(store, seq: 2, id: m2, tagIDs: [tagA, tagB])
        try await seedMistake(store, seq: 3, id: m3, tagIDs: [tagB])

        #expect(try await store.fetchMistakes().count == 3)
        let byA = try await store.fetchMistakes(tagID: tagA).map(\.id)
        #expect(Set(byA) == [m1, m2])
        let byB = try await store.fetchMistakes(tagID: tagB).map(\.id)
        #expect(Set(byB) == [m2, m3])
        #expect(try await store.fetchMistakes(tagID: UUID()).isEmpty)
    }

    @Test("编辑打标：updateLocalMistake 带 tagIDs，mutation payload 的 tag_ids 全量上行（§4.1）")
    func updateMistakeWithTagIDs() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let tagA = UUID()
        let tagB = UUID()
        let id = UUID()
        try await seedMistake(store, seq: 42, id: id, tagIDs: [tagA])

        var edited = try #require(await store.fetchMistake(id: id))
        #expect(edited.tagIDs == [tagA])
        edited.tagIDs = [tagA, tagB]
        try await store.updateLocalMistake(edited)

        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        let mutation = try #require(pending.first)
        #expect(mutation.op == .update)
        #expect(mutation.baseSeq == 42)
        let payload = try #require(mutation.payload)
        #expect(payload["tag_ids"] == .array([
            .string(tagA.uuidString.lowercased()),
            .string(tagB.uuidString.lowercased()),
        ]))
        // 本地重读即时反映（本地库 SSOT），筛选随之生效
        #expect(try await store.fetchMistake(id: id)?.tagIDs == [tagA, tagB])
        #expect(try await store.fetchMistakes(tagID: tagB).map(\.id) == [id])
    }

    // MARK: - tag 软删下行（op=delete，payload null；与 mistakes delete 同构，§5.2）

    @Test("下行：tag op=delete（payload 缺省）删本地行，游标前进；复数别名 \"tags\" 同路")
    func pullTagDeleteRemovesLocalRow() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let idA = UUID()
        let idB = UUID()
        try await store.applyChanges([
            tagChange(seq: 10, id: idA, name: "粗心大意", sortOrder: 0, system: true),
            tagChange(seq: 11, id: idB, name: "期中复习", sortOrder: 1, system: false),
        ], nextCursor: 11, scope: .userData)
        #expect(try await store.fetchTags().count == 2)

        try await store.applyChanges([
            PullChange(syncSeq: 12, entityType: "tag", entityID: idA, op: .delete),
            PullChange(syncSeq: 13, entityType: "tags", entityID: idB, op: .delete),
        ], nextCursor: 13, scope: .userData)

        #expect(try await store.fetchTags().isEmpty)
        // 整批提交后游标前进（§5.2 单事务）
        #expect(try await store.cursor(for: .userData) == 13)
    }

    @Test("下行：wire JSON 的 payload null 解码为 nil（删除事件无载荷）")
    func pullTagDeleteNullPayloadDecoding() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await store.applyChanges([
            tagChange(seq: 5, id: id, name: "待删", sortOrder: 0, system: false),
        ], nextCursor: 5, scope: .userData)

        // 服务端下行原文：payload 显式 null（软删 tombstone 无载荷）
        let wire = """
            {"sync_seq":10245,"entity_type":"tag","entity_id":"\(id.uuidString.lowercased())",\
            "op":"delete","updated_at":"2026-10-11T08:00:00Z","payload":null}
            """
        let change = try JSONCoding.makeDecoder().decode(PullChange.self, from: Data(wire.utf8))
        #expect(change.op == .delete)
        #expect(change.payload == nil)
        #expect(change.entityID == id)

        try await store.applyChanges([change], nextCursor: 10245, scope: .userData)
        #expect(try await store.fetchTags().isEmpty)
        #expect(try await store.cursor(for: .userData) == 10245)
    }

    @Test("下行：delete 幂等——重复下发/删不存在的 id 不报错，游标照常前进（重拉安全）")
    func pullTagDeleteIdempotent() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await store.applyChanges([
            tagChange(seq: 7, id: id, name: "幂等", sortOrder: 0, system: false),
        ], nextCursor: 7, scope: .userData)

        let delete = PullChange(syncSeq: 8, entityType: "tag", entityID: id, op: .delete)
        try await store.applyChanges([delete], nextCursor: 8, scope: .userData)
        // 断点重拉同一批：重复 delete 是空操作
        try await store.applyChanges([delete], nextCursor: 8, scope: .userData)
        // 删从未见过的 id 也是空操作
        try await store.applyChanges([
            PullChange(syncSeq: 9, entityType: "tag", entityID: UUID(), op: .delete),
        ], nextCursor: 9, scope: .userData)

        #expect(try await store.fetchTags().isEmpty)
        #expect(try await store.cursor(for: .userData) == 9)
    }

    @Test("下行：delete 后同 id upsert 复活（tombstone 可被更新的 update 复活，无需特殊处理）")
    func pullTagDeleteThenUpsertRevives() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await store.applyChanges([
            tagChange(seq: 20, id: id, name: "原标签", sortOrder: 0, system: false),
            PullChange(syncSeq: 21, entityType: "tag", entityID: id, op: .delete),
            tagChange(seq: 22, id: id, name: "复活标签", sortOrder: 3, system: false),
        ], nextCursor: 22, scope: .userData)

        let tags = try await store.fetchTags()
        #expect(tags.count == 1)
        #expect(tags[0].id == id)
        #expect(tags[0].name == "复活标签")
        #expect(tags[0].sortOrder == 3)
        let row = try await store.dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT sync_status, sync_seq FROM tags WHERE id = ?",
                             arguments: [id.uuidString.lowercased()])
        }
        #expect(row?["sync_status"] == "SYNCED")
        #expect(row?["sync_seq"] == 22)
    }

    @Test("防御：tag 删除下行后，tags 列表不再含该 id（驱动 UI 筛选 chip 消失 + 选中回全部），错题列表不受影响")
    func pullTagDeleteLeavesMistakesReadable() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let tagID = UUID()
        let other = UUID()
        let m1 = UUID()
        try await store.applyChanges([
            tagChange(seq: 1, id: tagID, name: "将删", sortOrder: 0, system: false),
            tagChange(seq: 2, id: other, name: "保留", sortOrder: 1, system: false),
        ], nextCursor: 2, scope: .userData)
        try await seedMistake(store, seq: 3, id: m1, tagIDs: [tagID, other])
        #expect(try await store.fetchMistakes(tagID: tagID).map(\.id) == [m1])

        try await store.applyChanges([
            PullChange(syncSeq: 4, entityType: "tag", entityID: tagID, op: .delete),
        ], nextCursor: 4, scope: .userData)

        // tags 表是筛选 chips 与「选中标签消失回全部」防御（MistakeListViewModel.load）
        // 的数据源：已删 id 不再出现，UI 不会再用它做筛选
        #expect(try await store.fetchTags().map(\.id) == [other])
        // 错题行不动：全量列表照常；payload 的 tag_ids 原样保留悬挂 id，
        // 由错题下次下行对齐（服务端 ListMistakeTags 已过滤已删标签），
        // 展示层按 tags 表 join 自然忽略已删 id
        let all = try await store.fetchMistakes()
        #expect(all.map(\.id) == [m1])
        #expect(all[0].tagIDs == [tagID, other])
    }
}
