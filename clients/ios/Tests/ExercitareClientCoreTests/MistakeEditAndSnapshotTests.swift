import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

/// 错题本地编辑与历史版本的落库用例：
/// updateLocalMistake（payload 回写 + PENDING + op=update 入队，§4.1）、
/// fetchMistakeSnapshots（local_snapshots 倒序只读，§6.3）、mistakes.difficulty 索引列（v3 迁移）。
struct MistakeEditAndSnapshotTests {

    /// 落一条已同步（SYNCED, sync_seq=42）的错题，模拟编辑前的既有数据
    private func seedSyncedMistake(
        _ store: GRDBLocalStore, id: UUID, stem: String, difficulty: Int? = nil
    ) async throws {
        var fields: [String: JSONValue] = [
            "id": .string(id.uuidString.lowercased()),
            "subject_id": .int(1),
            "content": .object(["stem_text": .string(stem)]),
            "mastery": .string("UNMASTERED"),
            "source": .string("作业"),
        ]
        if let difficulty { fields["difficulty"] = .int(Int64(difficulty)) }
        try await store.applyChanges([
            PullChange(syncSeq: 42, entityType: "mistake", entityID: id, op: .upsert,
                       payload: .object(fields)),
        ], nextCursor: 42, scope: .userData)
    }

    @Test("本地编辑单事务：payload 回写 + sync_status PENDING + update mutation 入队（base_seq 取本地已知 seq）")
    func updateLocalMistakeWritesThrough() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await seedSyncedMistake(store, id: id, stem: "旧题干", difficulty: 2)

        var edited = try #require(await store.fetchMistake(id: id))
        edited.content.stemText = "新题干"
        edited.content.answer = "42"
        edited.content.analysis = "新解析"
        edited.difficulty = 4
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.updateLocalMistake(edited, now: now)

        // mistakes 行：payload 回写 + PENDING + 索引列更新
        let row = try await store.dbQueue.read { db -> (payload: String, status: String, difficulty: Int64?, subjectID: Int64?)? in
            try Row.fetchOne(db, sql: "SELECT payload, sync_status, difficulty, subject_id FROM mistakes WHERE id = ?",
                             arguments: [id.uuidString.lowercased()]).map { row in
                (row["payload"], row["sync_status"], row["difficulty"], row["subject_id"])
            }
        }
        #expect(row?.status == "PENDING")
        #expect(row?.difficulty == 4)
        #expect(row?.subjectID == 1)
        let stored = try GRDBLocalStore.decodePayload(try #require(row?.payload))
        #expect(stored["content"]?["stem_text"] == .string("新题干"))
        #expect(stored["content"]?["answer"] == .string("42"))
        #expect(stored["difficulty"] == .int(4))

        // mutation 入队：op=update、base_seq=42（本地已知的最大 sync_seq）、全量字段 payload
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 1)
        let mutation = try #require(pending.first)
        #expect(mutation.entityType == "mistake")
        #expect(mutation.entityID == id)
        #expect(mutation.op == .update)
        #expect(mutation.baseSeq == 42)
        let payload = try #require(mutation.payload)
        #expect(payload["subject_id"] == .int(1))
        #expect(payload["source"] == .string("作业"))
        #expect(payload["difficulty"] == .int(4))
        #expect(payload["kp_ids"] == .array([]))
        #expect(payload["tag_ids"] == .array([]))
        #expect(payload["content"]?["stem_text"] == .string("新题干"))
        #expect(payload["content"]?["analysis"] == .string("新解析"))
    }

    @Test("本地编辑：编辑后重读 detail 即时反映（本地库 SSOT）")
    func updateLocalMistakeVisibleOnReread() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await seedSyncedMistake(store, id: id, stem: "旧题干")

        var edited = try #require(await store.fetchMistake(id: id))
        edited.content.stemText = "改后的题干"
        try await store.updateLocalMistake(edited)

        let reloaded = try await store.fetchMistake(id: id)
        #expect(reloaded?.content.stemText == "改后的题干")
    }

    @Test("本地编辑：错题不存在时抛错，不产生队列垃圾")
    func updateLocalMistakeMissingThrows() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let ghost = Mistake(id: UUID(), subjectID: 1, content: MistakeContent(stemText: "不存在"))

        await #expect(throws: DatabaseError.self) {
            try await store.updateLocalMistake(ghost)
        }
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.isEmpty)
    }

    @Test("历史版本：冲突快照按时间倒序返回，题干摘要可从 payload 解析")
    func fetchMistakeSnapshotsOrderedDesc() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await seedSyncedMistake(store, id: id, stem: "版本一")

        // 两次冲突：本地版本依次被 seq=100/101 的服务端版本覆盖（§6.3 快照 + 覆盖）
        let serverV2: JSONValue = .object([
            "id": .string(id.uuidString.lowercased()),
            "subject_id": .int(1),
            "content": .object(["stem_text": .string("版本二")]),
        ])
        try await store.resolveConflict(
            mutationID: UUID(), entityType: "mistake", entityID: id,
            serverVersion: serverV2, syncSeq: 100
        )
        let serverV3: JSONValue = .object([
            "id": .string(id.uuidString.lowercased()),
            "subject_id": .int(1),
            "content": .object(["stem_text": .string("版本三")]),
        ])
        try await store.resolveConflict(
            mutationID: UUID(), entityType: "mistake", entityID: id,
            serverVersion: serverV3, syncSeq: 101
        )

        let snapshots = try await store.fetchMistakeSnapshots(mistakeID: id)
        #expect(snapshots.count == 2)
        // 倒序：最新的覆盖（被 seq=101 覆盖的「版本二」）在前
        #expect(snapshots[0].overwrittenBySeq == 101)
        #expect(snapshots[0].stemSummary == "版本二")
        #expect(snapshots[1].overwrittenBySeq == 100)
        #expect(snapshots[1].stemSummary == "版本一")
        #expect(snapshots[0].entityID == id.uuidString.lowercased())

        // 不影响其他实体 / 其他错题的快照查询
        let other = try await store.fetchMistakeSnapshots(mistakeID: UUID())
        #expect(other.isEmpty)
    }

    @Test("difficulty 索引列：createLocalMistake 落列、下行 upsert 从 payload 提取")
    func difficultyColumnMaintained() async throws {
        let store = try GRDBLocalStore.makeInMemory()

        // 录入链路：difficulty 落索引列
        let created = try await store.createLocalMistake(
            subjectID: 1, imageObjectKeys: ["u1/a.jpg"], difficulty: 3
        )
        // 下行链路：upsertEntity 从 payload 提取 difficulty
        let pulledID = UUID()
        try await store.applyChanges([
            PullChange(syncSeq: 1, entityType: "mistake", entityID: pulledID, op: .upsert,
                       payload: .object([
                           "id": .string(pulledID.uuidString.lowercased()),
                           "subject_id": .int(1),
                           "content": .object(["stem_text": .string("下行题")]),
                           "difficulty": .int(5),
                       ])),
        ], nextCursor: 1, scope: .userData)
        // 无 difficulty 的下行：列保持 NULL
        let plainID = UUID()
        try await store.applyChanges([
            PullChange(syncSeq: 2, entityType: "mistake", entityID: plainID, op: .upsert,
                       payload: .object([
                           "id": .string(plainID.uuidString.lowercased()),
                           "subject_id": .int(1),
                           "content": .object(["stem_text": .string("无难度题")]),
                       ])),
        ], nextCursor: 2, scope: .userData)

        let rows = try await store.dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, difficulty FROM mistakes")
                .reduce(into: [String: Int64?]()) { dict, row in
                    dict[row["id"]] = row["difficulty"]
                }
        }
        #expect(rows[created.id.uuidString.lowercased()]! == 3)
        #expect(rows[pulledID.uuidString.lowercased()]! == 5)
        #expect(rows[plainID.uuidString.lowercased()]! == nil)
    }
}
