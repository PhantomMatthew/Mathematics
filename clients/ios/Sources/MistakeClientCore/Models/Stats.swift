import Foundation

public enum StatsRange: String, Codable, CaseIterable, Sendable {
    case week
    case month
    case quarter
}

public struct StatsOverview: Codable, Hashable, Sendable {
    public var totalMistakes: Int
    public var masteredCount: Int
    public var masteryRate: Double
    public var streakDays: Int
    public var weekNewCount: Int
    public var weekReviewCount: Int

    public init(totalMistakes: Int = 0, masteredCount: Int = 0, masteryRate: Double = 0, streakDays: Int = 0, weekNewCount: Int = 0, weekReviewCount: Int = 0) {
        self.totalMistakes = totalMistakes
        self.masteredCount = masteredCount
        self.masteryRate = masteryRate
        self.streakDays = streakDays
        self.weekNewCount = weekNewCount
        self.weekReviewCount = weekReviewCount
    }

    enum CodingKeys: String, CodingKey {
        case totalMistakes = "total_mistakes"
        case masteredCount = "mastered_count"
        case masteryRate = "mastery_rate"
        case streakDays = "streak_days"
        case weekNewCount = "week_new_count"
        case weekReviewCount = "week_review_count"
    }
}

public struct WeaknessItem: Codable, Identifiable, Hashable, Sendable {
    public var kp: KnowledgePoint
    public var mistakeCount: Int
    public var unmasteredCount: Int
    public var totalLapses: Int
    public var weaknessScore: Double

    public var id: Int64 { kp.id }

    public init(kp: KnowledgePoint, mistakeCount: Int = 0, unmasteredCount: Int = 0, totalLapses: Int = 0, weaknessScore: Double = 0) {
        self.kp = kp
        self.mistakeCount = mistakeCount
        self.unmasteredCount = unmasteredCount
        self.totalLapses = totalLapses
        self.weaknessScore = weaknessScore
    }

    enum CodingKeys: String, CodingKey {
        case kp
        case mistakeCount = "mistake_count"
        case unmasteredCount = "unmastered_count"
        case totalLapses = "total_lapses"
        case weaknessScore = "weakness_score"
    }
}

public struct TrendPoint: Codable, Hashable, Sendable {
    public var date: String
    public var newMistakes: Int
    public var reviewed: Int
    public var mastered: Int

    public init(date: String, newMistakes: Int = 0, reviewed: Int = 0, mastered: Int = 0) {
        self.date = date
        self.newMistakes = newMistakes
        self.reviewed = reviewed
        self.mastered = mastered
    }

    enum CodingKeys: String, CodingKey {
        case date
        case newMistakes = "new_mistakes"
        case reviewed
        case mastered
    }
}

public struct StatsSnapshot: Hashable, Sendable {
    public var overview: StatsOverview
    public var weakness: [WeaknessItem]
    public var trend: [TrendPoint]

    public init(overview: StatsOverview, weakness: [WeaknessItem] = [], trend: [TrendPoint] = []) {
        self.overview = overview
        self.weakness = weakness
        self.trend = trend
    }
}
