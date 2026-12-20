import Foundation
import Testing
@testable import ExercitareClientCore

struct CurriculumMetadataTests {
    @Test("旧目录按学段推断年级，但审核状态保持未知")
    func legacyFallback() throws {
        for (stage, span) in [("primary", 1...6), ("junior", 7...9), ("senior", 10...12)] {
            let item = try JSONCoding.makeDecoder().decode(Curriculum.self, from: Data(
                #"{"id":1,"subject_id":99,"name":"旧版本","stage":"\#(stage)"}"#.utf8))
            #expect(item.gradeSpan == span)
            #expect(item.reviewLabel == "未审核")
            #expect(item.subtitle?.contains("版本未注明") == true)
        }
        let unknown = Curriculum(id: 1, subjectID: 99, name: "未知版本", stage: "future")
        #expect(unknown.gradeSpan == nil)
        #expect(unknown.includesGrade(12))
        #expect(unknown.reviewLabel == "未审核")
    }

    @Test("明确显示课程范围、版本与审核状态，框架和草案不能被标为已审核")
    func labelsAndRoundtrip() throws {
        for (scope, label) in [("core", "课程框架"), ("required", "必修"), ("elective", "选修"), ("mixed", "含选修")] {
            let metadata = CurriculumMetadata(version: "2.0.0", gradeMin: 11, gradeMax: 12,
                courseScope: scope, reviewStatus: "reviewed", basedOn: "课程标准",
                reviewedBy: "教师组", reviewedAt: "2026-10-29T00:00:00Z")
            let item = Curriculum(id: 1, subjectID: 99, name: "课程", stage: "senior", metadata: metadata)
            let decoded = try JSONCoding.makeDecoder().decode(Curriculum.self, from: JSONCoding.makeEncoder().encode(item))
            #expect(decoded.metadata == metadata)
            #expect(decoded.gradeSpan == 11...12)
            #expect(decoded.courseScopeLabel == label)
            #expect(decoded.reviewLabel == "已审核")
            #expect(decoded.subtitle?.contains("版本 2.0.0") == true)
            #expect(decoded.subtitle?.contains("依据：课程标准") == true)
        }
        for status in ["", "unreviewed", "future"] {
            #expect(Curriculum(id: 1, subjectID: 99, name: "课程",
                metadata: .init(reviewStatus: status)).reviewLabel == "未审核")
        }
        for item in [
            Curriculum(id: 1, subjectID: 99, name: "课程", metadata: .init(reviewStatus: "draft")),
            Curriculum(id: 1, subjectID: 99, name: "课程", metadata: .init(version: "1.0.0-draft", reviewStatus: "reviewed")),
            Curriculum(id: 1, subjectID: 99, code: "primary-framework", name: "课程", metadata: .init(reviewStatus: "reviewed")),
            Curriculum(id: 1, subjectID: 99, name: "高中课程框架（待审核）")
        ] {
            #expect(item.reviewLabel == "草案（待审核）")
            #expect(item.subtitle?.contains("已审核") == false)
        }
    }

    @Test("年级筛选保留已选初中版本，全年级支持跨年级浏览")
    func gradeFiltering() {
        let items = [
            Curriculum(id: 1, subjectID: 99, name: "旧初中", stage: "junior"),
            Curriculum(id: 2, subjectID: 99, name: "高中 A", stage: "senior", metadata: .init(gradeMin: 10, gradeMax: 10)),
            Curriculum(id: 3, subjectID: 99, name: "高中 B", stage: "senior", metadata: .init(gradeMin: 11, gradeMax: 12)),
            Curriculum(id: 4, subjectID: 99, name: "未知", stage: "future")
        ]
        let selections = [99: 1]
        for (grade, expected) in [(10, [1, 2]), (11, [1, 3]), (0, [1, 2, 3])] {
            #expect(CurriculumFilter.selectable(items, subjectID: 99, selectedID: selections[99],
                stage: .senior, grade: grade).map(\.id) == expected)
        }
        #expect(CurriculumFilter.selectable(items, subjectID: 99, selectedID: 1,
            stage: .all, grade: 1).map(\.id) == [1, 4])
        #expect(Curriculum(id: 5, subjectID: 99, name: "非法范围", stage: "primary",
            metadata: .init(gradeMin: 12, gradeMax: 1)).gradeSpan == 1...6)
    }

    @Test("catalog 全量重建与增量 upsert 保留 metadata，并使用动态学科")
    func catalogRoundtrip() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        let payload = """
        {"id":99,"subject_id":99,"code":"primary-framework","name":"音乐框架（待审核）","stage":"primary",
         "metadata":{"version":"1.0.0-draft","grade_min":1,"grade_max":6,"course_scope":"core","review_status":"draft",
                     "based_on":"课程标准","reviewed_by":"pending-teacher-review","reviewed_at":"2026-10-29T00:00:00Z"}}
        """
        func change(seq: Int, type: String = "curriculum", payload: String) throws -> PullChange {
            try JSONCoding.makeDecoder().decode(PullChange.self, from: Data("""
            {"sync_seq":\(seq),"entity_type":"\(type)","entity_id":"99","op":"upsert","payload":\(payload)}
            """.utf8))
        }
        try await store.applyChanges([try change(seq: 1, payload: payload)], nextCursor: 1, scope: .catalog)
        let original = try #require(try await store.fetchCurricula().first)
        #expect(original.metadata?.basedOn == "课程标准")
        try await store.rebuildScope(.catalog)
        try await store.applyChanges([
            try change(seq: 2, type: "subject", payload: #"{"id":99,"name":"音乐"}"#),
            try change(seq: 3, type: "curricula", payload: payload)
        ], nextCursor: 3, scope: .catalog)
        #expect(try await store.fetchCurricula().first?.metadata == original.metadata)
        #expect(try await store.fetchSubjects().map(\.name) == ["音乐"])
        try await store.validateCatalogSelection(subjectID: 99)
        try await store.applyChanges([
            try change(seq: 4, payload: payload.replacingOccurrences(of: "1.0.0-draft", with: "1.1.0-draft"))
        ], nextCursor: 4, scope: .catalog)
        let updated = try #require(try await store.fetchCurricula().first)
        #expect(updated.metadata?.version == "1.1.0-draft")
        #expect(updated.metadata?.gradeMax == 6)
        #expect(updated.metadata?.reviewedBy == "pending-teacher-review")
        #expect(updated.metadata?.reviewedAt == "2026-10-29T00:00:00Z")
    }
}
