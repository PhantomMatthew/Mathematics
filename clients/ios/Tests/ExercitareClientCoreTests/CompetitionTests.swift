import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

@Test("题库文档保留小问、代码块、权利和标签提议")
func competitionDocumentDecoding() {
    let document = ContentDocument(.object([
        "id": .string("11111111-1111-1111-1111-111111111111"),
        "kind": .string("problem"), "subject_id": .int(1), "revision": .int(3),
        "problem": .object([
            "title": .string("程序输出"),
            "stem": .object(["text": .string("题干")]),
            "code_blocks": .array([.object(["language": .string("text"), "source": .string("print(1)")])]),
            "parts": .array([.object([
                "label": .string("(1)"), "prompt": .object(["text": .string("输出什么")]),
                "answer_type": .string("program_output"), "answer": .string(""), "solution": .string(""), "max_score": .int(5),
            ])]),
            "kp_ids": .array([.int(101)]), "stages": .array([.string("junior")]), "difficulty": .int(3),
            "proposed_tags": .array([.object(["key": .string("p1"), "facet": .string("topic"), "name": .string("程序阅读")])]),
            "provenance": .object(["year": .int(2025), "source_title": .string("授权样题")]),
            "rights": .object(["license": .string("permission"), "rights_holder": .string("holder"), "evidence_note": .string("contract")]),
        ]),
    ]))
    #expect(document.problem?.codeBlocks.count == 1)
    #expect(document.problem?.parts.first?.answerType == "program_output")
    #expect(document.problem?.proposedTags.count == 1)
}

@Test("教师评分优先于自动得分并暴露 attempt_id")
func practiceAttemptReview() {
    let attempt = UUID()
    let review = AttemptReview(attemptID: attempt, reviewerID: nil, scoreRatio: 0.5, comment: "过程分", version: 2)
    let item = PracticeResultItem(itemID: UUID(), isCorrect: false, scoreRatio: 0, review: review, attemptID: attempt)
    #expect(item.effectiveScoreRatio == 0.5)
    #expect(item.verdict == .partial)
    #expect(item.attemptID == attempt)
}

@Test("catalog 竞赛实体与 BANK 作答同步落库")
func competitionCatalogAndBankSync() async throws {
    let store = try GRDBLocalStore.makeInMemory()
    try await store.applyChanges([
        PullChange(syncSeq: 1, entityType: "competition_track", entityIDText: "1", op: .upsert, payload: .object(["id": .int(1), "name": .string("数学竞赛")])),
        PullChange(syncSeq: 2, entityType: "competition_node", entityIDText: "101", op: .upsert, payload: .object(["id": .int(101), "track_id": .int(1), "name": .string("数论")])),
        PullChange(syncSeq: 3, entityType: "competition_edge", entityIDText: "201", op: .upsert, payload: .object(["id": .int(201), "from_kp": .int(100), "to_kp": .int(101)])),
    ], nextCursor: 3, scope: .catalog)
    let attempt = UUID()
    try await store.applyChanges([
        PullChange(syncSeq: 1, entityType: "bank_practice_attempt", entityID: attempt, op: .upsert, payload: .object([
            "id": .string(attempt.uuidString), "set_id": .string(UUID().uuidString), "score_ratio": .number(0.5),
        ])),
    ], nextCursor: 1, scope: .practiceData)
    #expect(try await store.practiceAttemptScoreRatio(id: attempt) == 0.5)
    let names = try await store.dbQueue.read { db in
        try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'competition_%' ORDER BY name")
    }
    #expect(names == ["competition_edges", "competition_nodes", "competition_tracks"])
}


@Test("编辑器原样保留图片、代码块与试卷分组")
func competitionEditorPreservesOriginalStructure() {
    let problem = ContentProblem(.object([
        "code_blocks": .array([
            .object(["language": .string("cpp"), "source": .string("int main() {}"), "caption": .string("参考程序")]),
            .object(["language": .string("text"), "source": .string("sample")]),
        ]),
        "images": .array([.string("content/author/image.png")]),
    ]))
    let source = "int main() {}\nsample"
    let blocks = CompetitionEditorCodec.codeBlocks(original: problem, originalText: source, editedText: source)
    #expect(blocks.count == 2)
    #expect(blocks[0]["caption"]?.stringValue == "参考程序")
    #expect(problem.images == ["content/author/image.png"])

    let paper = ContentPaper(.object([
        "sections": .array([
            .object(["title": .string("选择"), "items": .array([.object(["content_id": .string("p1"), "revision": .int(2)])])]),
            .object(["title": .string("证明"), "items": .array([.object(["content_id": .string("p2"), "revision": .int(3)])])]),
        ]),
    ]))
    let unchanged = CompetitionEditorCodec.paperSections(original: paper, selectedIDs: ["p1", "p2"], available: [])
    #expect(unchanged.map { $0["title"]?.stringValue } == ["选择", "证明"])
    let added = ContentDocument(.object(["id": .string("p3"), "published_revision": .int(4)]))
    let changed = CompetitionEditorCodec.paperSections(original: paper, selectedIDs: ["p2", "p3"], available: [added])
    #expect(changed.count == 1)
    #expect(changed[0]["title"]?.stringValue == "证明")
    #expect(changed[0]["items"]?.arrayValue?.count == 2)
    #expect(changed[0]["items"]?.arrayValue?[1]["revision"]?.intValue == 4)
}
