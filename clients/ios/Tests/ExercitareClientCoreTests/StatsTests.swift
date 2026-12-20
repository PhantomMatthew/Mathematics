import Foundation
import Testing
@testable import ExercitareClientCore

@Suite(.serialized)
struct StatsTests {
    private func makeClient() -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" }
        )
    }

    @Test("统计总览：GET /stats/overview 解码")
    func overviewRoundTrip() async throws {
        StubURLProtocol.setHandler(forPath: "/stats/overview") { request in
            StubURLProtocolSupport.jsonResponse(request, json: """
            {"total_mistakes":12,"mastered_count":5,"mastery_rate":0.42,"streak_days":4,"week_new_count":3,"week_review_count":9}
            """)
        }

        let overview = try await makeClient().getStatsOverview()

        #expect(overview.totalMistakes == 12)
        #expect(overview.masteredCount == 5)
        #expect(overview.masteryRate == 0.42)
        #expect(overview.streakDays == 4)
        #expect(overview.weekNewCount == 3)
        #expect(overview.weekReviewCount == 9)
    }

    @Test("薄弱统计：学科与 top 查询参数及 items 解码")
    func weaknessRoundTrip() async throws {
        let observed = TokenRefreshTests.LockedBox<String?>(nil)
        StubURLProtocol.setHandler(forPath: "/stats/weakness") { request in
            observed.withLock { $0 = request.url?.query }
            return StubURLProtocolSupport.jsonResponse(request, json: """
            {"items":[{"kp":{"id":11,"name":"一元二次方程"},"mistake_count":6,"unmastered_count":3,"total_lapses":2,"weakness_score":4.5}]}
            """)
        }

        let items = try await makeClient().getStatsWeakness(subjectID: 1, top: 8)

        #expect(observed.get()?.contains("subject_id=1") == true)
        #expect(observed.get()?.contains("top=8") == true)
        #expect(items.single?.kp.id == 11)
        #expect(items.single?.kp.name == "一元二次方程")
        #expect(items.single?.weaknessScore == 4.5)
    }

    @Test("趋势统计：range 与学科参数及 points 解码")
    func trendRoundTrip() async throws {
        let observed = TokenRefreshTests.LockedBox<String?>(nil)
        StubURLProtocol.setHandler(forPath: "/stats/trend") { request in
            observed.withLock { $0 = request.url?.query }
            return StubURLProtocolSupport.jsonResponse(request, json: """
            {"points":[{"date":"2026-10-26","new_mistakes":2,"reviewed":7,"mastered":1}]}
            """)
        }

        let points = try await makeClient().getStatsTrend(range: .quarter, subjectID: 1)

        #expect(observed.get()?.contains("range=quarter") == true)
        #expect(observed.get()?.contains("subject_id=1") == true)
        #expect(points.single?.date == "2026-10-26")
        #expect(points.single?.newMistakes == 2)
        #expect(points.single?.reviewed == 7)
        #expect(points.single?.mastered == 1)
    }
}

private extension Collection {
    var single: Element? { count == 1 ? first : nil }
}
