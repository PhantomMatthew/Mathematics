import Foundation
import Testing
@testable import ExercitareClientCore

/// 跨端一致性测试：跑通仓库根 review_algorithm_test_cases.json（spec v1.0）全部 8 个用例。
/// Go（pkg/reviewengine）/ Swift / Kotlin 三套实现必须同例验证（ARCHITECTURE.md §4.6）。
struct ReviewEngineTests {

    // MARK: - 用例文件结构（snake_case JSON → camelCase 属性）

    private struct SpecFile: Decodable {
        let specVersion: String
        let cases: [SpecCase]
    }

    private struct SpecCase: Decodable {
        struct Input: Decodable {
            let state: StateDTO
            let grade: String
            let reviewedAt: String
        }
        struct Expected: Decodable {
            let state: StateDTO
            let nextReviewAt: String
        }
        struct Step: Decodable {
            let grade: String
            let expectedInterval: Double
            let expectedMastery: String
            let expectedConsecutive: Int
        }

        let id: String
        let name: String
        // 单步用例
        let input: Input?
        let expected: Expected?
        // 长序列用例（S1）
        let steps: [Step]?
        let initialState: StateDTO?
        let finalExpected: StateDTO?
    }

    private struct StateDTO: Decodable {
        let intervalDays: Double
        let easeFactor: Double
        let reviewCount: Int
        let lapseCount: Int
        let consecutiveRemembered: Int
        let mastery: String

        func toState() -> ReviewEngine.State {
            ReviewEngine.State(
                intervalDays: intervalDays,
                easeFactor: easeFactor,
                reviewCount: reviewCount,
                lapseCount: lapseCount,
                consecutiveRemembered: consecutiveRemembered,
                mastery: Mastery(rawValue: mastery)!
            )
        }
    }

    private static func loadSpec() throws -> SpecFile {
        // SwiftPM 资源（拷贝自仓库根 review_algorithm_test_cases.json）
        let url = try #require(
            Bundle.module.url(forResource: "review_algorithm_test_cases", withExtension: "json"),
            "缺少测试资源 review_algorithm_test_cases.json"
        )
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let spec = try decoder.decode(SpecFile.self, from: data)
        // 守卫：规格版本变更时强制人工确认本实现的语义是否需同步更新
        #expect(spec.specVersion == "1.0", "spec_version 已变更，请先核对规则再更新实现")
        return spec
    }

    private static func parseDate(_ text: String) throws -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return try #require(f.date(from: text), "时间格式非法: \(text)")
    }

    // MARK: - 单步用例（R1-R3 / F1-F2 / G1-G2，共 7 个）

    @Test("单步用例：评分后状态与 next_review_at 符合预期")
    func singleStepCases() throws {
        let spec = try Self.loadSpec()
        let singleStepCases = spec.cases.filter { $0.input != nil }
        #expect(singleStepCases.count == 7, "应包含 7 个单步用例")

        for c in singleStepCases {
            let input = try #require(c.input)
            let expected = try #require(c.expected)
            let grade = try #require(Grade(rawValue: input.grade))
            let reviewedAt = try Self.parseDate(input.reviewedAt)

            let next = ReviewEngine.schedule(input.state.toState(), grade: grade)
            let want = expected.state.toState()

            #expect(next == want, "\(c.id)（\(c.name)）状态不符")

            let nextReviewAt = ReviewEngine.nextReviewAt(next, reviewedAt: reviewedAt)
            let wantAt = try Self.parseDate(expected.nextReviewAt)
            #expect(
                abs(nextReviewAt.timeIntervalSince(wantAt)) < 0.5,
                "\(c.id)（\(c.name)）next_review_at 不符：得 \(nextReviewAt)，期望 \(wantAt)"
            )
        }
    }

    // MARK: - 长序列回放（S1：R→R→R→FORGOT→R→FUZZY→R→R）

    @Test("S1 长序列回放：逐步应用并比对每一步状态")
    func fullSequenceCase() throws {
        let spec = try Self.loadSpec()
        let c = try #require(spec.cases.first { $0.steps != nil }, "缺少长序列用例 S1")
        let steps = try #require(c.steps)
        var state = try #require(c.initialState).toState()

        for (index, step) in steps.enumerated() {
            let grade = try #require(Grade(rawValue: step.grade))
            state = ReviewEngine.schedule(state, grade: grade)
            #expect(state.intervalDays == step.expectedInterval, "S1 第 \(index + 1) 步 interval 不符")
            #expect(state.mastery.rawValue == step.expectedMastery, "S1 第 \(index + 1) 步 mastery 不符")
            #expect(state.consecutiveRemembered == step.expectedConsecutive, "S1 第 \(index + 1) 步 consecutive 不符")
        }

        let want = try #require(c.finalExpected).toState()
        #expect(state == want, "S1 最终状态不符")
    }

    // MARK: - 补充：首次录入初始状态（spec rules 末条）

    @Test("首次录入：interval=1.0, ease=2.5, UNMASTERED，次日复习")
    func initialState() throws {
        let s = ReviewEngine.initial
        #expect(s.intervalDays == 1.0)
        #expect(s.easeFactor == 2.5)
        #expect(s.mastery == .unmastered)
        #expect(s.reviewCount == 0 && s.lapseCount == 0 && s.consecutiveRemembered == 0)

        let created = Date(timeIntervalSince1970: 1_760_000_000)
        #expect(ReviewEngine.nextReviewAt(s, reviewedAt: created) == created.addingTimeInterval(86400))
    }
}
