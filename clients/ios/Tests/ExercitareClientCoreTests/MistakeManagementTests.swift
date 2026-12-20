import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

struct MistakeManagementTests {
    @Test("服务端下行的复习计划省略值为 0 的计数字段，缺省按 0 读")
    func decodesReviewPlanWithoutZeroCounters() throws {
        let json = #"{"id":"f45ab198-cb4b-4cd0-bb1f-67ce9ee570f3","mistake_id":"489272c5-5a5a-5916-8375-cb8a14d4c95b","next_review_at":"2026-12-17T14:14:17.649950Z","interval_days":1,"ease_factor":2.5,"mastery":"UNMASTERED"}"#
        let plan = try JSONCoding.makeDecoder().decode(ReviewPlan.self, from: Data(json.utf8))
        #expect(plan.reviewCount == 0 && plan.lapseCount == 0 && plan.intervalDays == 1)
    }

    @Test("服务端下行的 kp_ids 是字符串（protojson int64），本地回写是数字，两种都能读")
    func decodesKnowledgePointIDsAsStringsOrNumbers() throws {
        func decode(_ kp: String) throws -> Mistake {
            let json = #"{"id":"489272c5-5a5a-5916-8375-cb8a14d4c95b","subject_id":1,"content":{"stem_text":"题"},"kp_ids":\#(kp)}"#
            return try JSONCoding.makeDecoder().decode(Mistake.self, from: Data(json.utf8))
        }
        #expect(try decode(#"["2261","4060"]"#).kpIDs == [2261, 4060])
        #expect(try decode("[2261]").kpIDs == [2261])
    }

    @Test("组合筛选：搜索题干/解析，学科/知识点/标签/掌握度条件取 AND")
    func combinedFiltering() {
        let tag = UUID()
        let first = Mistake(
            subjectID: 1,
            content: MistakeContent(stemText: "Quadratic Equation", analysis: "使用求根公式"),
            mastery: .reviewing,
            tagIDs: [tag], kpIDs: [11]
        )
        let second = Mistake(
            subjectID: 2,
            content: MistakeContent(stemText: "几何", analysis: "Quadratic 背景"),
            mastery: .mastered,
            tagIDs: [tag], kpIDs: [11]
        )
        let all = [first, second]

        #expect(MistakeFilter(query: " quadratic ").apply(to: all).map(\.id) == [first.id, second.id])
        #expect(MistakeFilter(query: "求根").apply(to: all).map(\.id) == [first.id])
        #expect(MistakeFilter(subjectID: 1, knowledgePointID: 11, tagID: tag, mastery: .reviewing)
            .apply(to: all).map(\.id) == [first.id])
        #expect(MistakeFilter(subjectID: 1, mastery: .mastered).apply(to: all).isEmpty)
        #expect(MistakeFilter().apply(to: all).count == 2)
    }

    @Test("手动新建：完整 content/kp/tag 入 create payload，同 id 幂等")
    func manualCreateAndIdempotency() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        let tag = UUID()
        let content = MistakeContent(stemText: "计算 1+1", stemLatex: "1+1=2", answer: "2", analysis: "加法")
        let first = try await store.createLocalMistake(
            id: id, subjectID: 1, imageObjectKeys: [], content: content,
            source: "manual", difficulty: 2, kpIDs: [11], tagIDs: [tag]
        )
        let second = try await store.createLocalMistake(
            id: id, subjectID: 1, imageObjectKeys: [], content: content,
            source: "manual", difficulty: 2, kpIDs: [11], tagIDs: [tag]
        )

        #expect(first == second)
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 1)
        let payload = try #require(pending.first?.payload)
        #expect(pending.first?.op == .create)
        #expect(payload["source"] == .string("manual"))
        #expect(payload["content"]?["stem_latex"] == .string("1+1=2"))
        #expect(payload["kp_ids"] == .array([.int(11)]))
        #expect(payload["tag_ids"] == .array([.string(tag.uuidString.lowercased())]))
    }

    @Test("本地删除：tombstone + delete mutation，base_seq 保留且复习读路径排除")
    func deleteWritesTombstoneAndMutation() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let id = UUID()
        try await store.applyChanges([
            PullChange(syncSeq: 42, entityType: "mistake", entityID: id, op: .upsert,
                       payload: .object(["id": .string(id.uuidString.lowercased()), "subject_id": .int(1)])),
        ], nextCursor: 42, scope: .userData)

        try await store.deleteLocalMistake(id: id)

        #expect(try await store.fetchMistake(id: id) == nil)
        let deleted = try await store.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT deleted FROM mistakes WHERE id = ?", arguments: [id.uuidString.lowercased()])
        }
        #expect(deleted == 1)
        let mutation = try #require(await store.pendingMutations(for: .userData, limit: 10).first)
        #expect(mutation.op == .delete)
        #expect(mutation.baseSeq == 42)
        #expect(mutation.payload == nil)
        await #expect(throws: DatabaseError.self) {
            try await store.deleteLocalMistake(id: id)
        }
    }
}
