import Foundation

/// 复习计划（openapi.yaml: ReviewPlan）。
/// 注意：review_plans 仅下行、服务端权威（SYNC_PROTOCOL.md §6.1），
/// 客户端不推送 plan 参数，只推送 review_logs。
public struct ReviewPlan: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var mistakeID: UUID
    public var nextReviewAt: Date
    public var intervalDays: Double
    public var easeFactor: Double
    public var reviewCount: Int
    public var lapseCount: Int
    /// 连续 REMEMBERED 次数。openapi 未列出但算法状态需要（spec v1.0 state_fields），
    /// 故设为可选以兼容服务端不下发的版本。
    public var consecutiveRemembered: Int?
    /// 掌握度（服务端可能冗余下发，客户端本地也可由算法推导）。
    public var mastery: Mastery?

    public init(
        id: UUID,
        mistakeID: UUID,
        nextReviewAt: Date,
        intervalDays: Double,
        easeFactor: Double,
        reviewCount: Int,
        lapseCount: Int,
        consecutiveRemembered: Int? = nil,
        mastery: Mastery? = nil
    ) {
        self.id = id
        self.mistakeID = mistakeID
        self.nextReviewAt = nextReviewAt
        self.intervalDays = intervalDays
        self.easeFactor = easeFactor
        self.reviewCount = reviewCount
        self.lapseCount = lapseCount
        self.consecutiveRemembered = consecutiveRemembered
        self.mastery = mastery
    }

    /// 服务端用 protojson 下发：值为 0 的字段（review_count / lapse_count 等）整个省略，
    /// 所以这些计数缺省按 0 读，否则新建的复习计划整条解不出来。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        mistakeID = try c.decode(UUID.self, forKey: .mistakeID)
        nextReviewAt = try c.decode(Date.self, forKey: .nextReviewAt)
        intervalDays = try c.decodeIfPresent(Double.self, forKey: .intervalDays) ?? 0
        easeFactor = try c.decodeIfPresent(Double.self, forKey: .easeFactor) ?? 2.5
        reviewCount = try c.decodeIfPresent(Int.self, forKey: .reviewCount) ?? 0
        lapseCount = try c.decodeIfPresent(Int.self, forKey: .lapseCount) ?? 0
        consecutiveRemembered = try c.decodeIfPresent(Int.self, forKey: .consecutiveRemembered)
        mastery = try c.decodeIfPresent(Mastery.self, forKey: .mastery)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case mistakeID = "mistake_id"
        case nextReviewAt = "next_review_at"
        case intervalDays = "interval_days"
        case easeFactor = "ease_factor"
        case reviewCount = "review_count"
        case lapseCount = "lapse_count"
        case consecutiveRemembered = "consecutive_remembered"
        case mastery
    }
}

/// 复习日志（append-only，永不冲突——SYNC_PROTOCOL.md §6.1）。
/// id 客户端生成，上行走 /sync/push（op=create）或在线时 POST /review/logs。
public struct ReviewLog: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var planID: UUID
    public var mistakeID: UUID
    public var grade: Grade
    public var durationMS: Int?
    public var reviewedAt: Date

    public init(
        id: UUID = UUID(),
        planID: UUID,
        mistakeID: UUID,
        grade: Grade,
        durationMS: Int? = nil,
        reviewedAt: Date = Date()
    ) {
        self.id = id
        self.planID = planID
        self.mistakeID = mistakeID
        self.grade = grade
        self.durationMS = durationMS
        self.reviewedAt = reviewedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case planID = "plan_id"
        case mistakeID = "mistake_id"
        case grade
        case durationMS = "duration_ms"
        case reviewedAt = "reviewed_at"
    }
}

/// 今日复习队列项（GET /review/today 响应元素：plan + mistake）。
public struct TodayReviewItem: Codable, Hashable, Sendable {
    public var plan: ReviewPlan
    public var mistake: Mistake

    public init(plan: ReviewPlan, mistake: Mistake) {
        self.plan = plan
        self.mistake = mistake
    }
}
