import Foundation

/// 间隔重复复习算法（SM-2 简化版）—— pkg/reviewengine/reviewengine.go 的 Swift 移植。
///
/// 唯一权威规格：仓库根 review_algorithm_test_cases.json（spec v1.0），
/// Go / Swift / Kotlin 三套实现必须行为一致并通过同一组用例（ARCHITECTURE.md §8）。
/// 对应规则见各函数注释；纯函数、无副作用，属于 Domain 层。
public enum ReviewEngine {

    // MARK: - 常量（spec v1.0 constants）

    /// 首次录入间隔（天）
    public static let initialIntervalDays = 1.0
    /// 难度系数（本版本恒定 2.5，不自动调整）
    public static let initialEaseFactor = 2.5
    /// FUZZY 间隔放大系数
    public static let fuzzyFactor = 1.2
    /// FUZZY 间隔上限（天）
    public static let fuzzyCapDays = 7.0
    /// FORGOT 间隔重置值（天）
    public static let forgotIntervalDays = 1.0
    /// 连续 REMEMBERED 达到此次数后 mastery 升为 MASTERED
    public static let masteredThreshold = 3
    /// 1 天 = 86400 秒（next_review_at 推算用，0.1 天 = 8640s）
    public static let secondsPerDay = 86400.0

    // MARK: - 状态

    /// 与 review_plans 表字段一一对应的算法状态。
    public struct State: Equatable, Sendable {
        public var intervalDays: Double
        public var easeFactor: Double
        public var reviewCount: Int
        public var lapseCount: Int
        public var consecutiveRemembered: Int
        public var mastery: Mastery

        public init(
            intervalDays: Double,
            easeFactor: Double,
            reviewCount: Int = 0,
            lapseCount: Int = 0,
            consecutiveRemembered: Int = 0,
            mastery: Mastery
        ) {
            self.intervalDays = intervalDays
            self.easeFactor = easeFactor
            self.reviewCount = reviewCount
            self.lapseCount = lapseCount
            self.consecutiveRemembered = consecutiveRemembered
            self.mastery = mastery
        }
    }

    /// 首次录入的初始状态：interval=1.0, ease=2.5, mastery=UNMASTERED，
    /// next_review_at = created_at + 1 day（由调用方用 nextReviewAt 计算）。
    public static var initial: State {
        State(intervalDays: initialIntervalDays, easeFactor: initialEaseFactor, mastery: .unmastered)
    }

    // MARK: - 状态转移

    /// 根据自评结果计算下一状态。
    ///
    /// - REMEMBERED: interval = round(interval * ease, 1)；consecutive += 1；
    ///   consecutive >= 3 → MASTERED，否则 REVIEWING
    /// - FUZZY:      interval = min(round(interval * 1.2, 1), 7.0)；consecutive 归零；
    ///   mastery 不变
    /// - FORGOT:     interval = 1.0；lapse += 1；consecutive 归零；
    ///   mastery 阶梯回退（MASTERED→REVIEWING→UNMASTERED）
    /// - 任何 grade：review_count += 1
    public static func schedule(_ s: State, grade g: Grade) -> State {
        var s = s
        s.reviewCount += 1
        switch g {
        case .remembered:
            s.intervalDays = roundTenth(s.intervalDays * s.easeFactor)
            s.consecutiveRemembered += 1
            s.mastery = s.consecutiveRemembered >= masteredThreshold ? .mastered : .reviewing
        case .fuzzy:
            s.intervalDays = min(roundTenth(s.intervalDays * fuzzyFactor), fuzzyCapDays)
            s.consecutiveRemembered = 0
            // FUZZY 不改变 mastery
        case .forgot:
            s.intervalDays = forgotIntervalDays
            s.lapseCount += 1
            s.consecutiveRemembered = 0
            s.mastery = demote(s.mastery)
        }
        return s
    }

    /// next_review_at = reviewed_at + interval_days（精确到秒）。
    public static func nextReviewAt(_ s: State, reviewedAt: Date) -> Date {
        reviewedAt.addingTimeInterval(s.intervalDays * secondsPerDay)
    }

    /// HALF_UP 保留 1 位小数（6.25 → 6.3），跨端一致的舍入规则。
    /// Swift `.toNearestOrAwayFromZero` 等价于 Go `math.Round`。
    static func roundTenth(_ x: Double) -> Double {
        (x * 10).rounded(.toNearestOrAwayFromZero) / 10
    }

    /// FORGOT 阶梯式回退：MASTERED→REVIEWING，其余→UNMASTERED。
    static func demote(_ m: Mastery) -> Mastery {
        m == .mastered ? .reviewing : .unmastered
    }
}

public extension ReviewPlan {
    /// 从服务端下发的 ReviewPlan 提取算法状态（字段缺失时回退初始值）。
    var engineState: ReviewEngine.State {
        ReviewEngine.State(
            intervalDays: intervalDays,
            easeFactor: easeFactor,
            reviewCount: reviewCount,
            lapseCount: lapseCount,
            consecutiveRemembered: consecutiveRemembered ?? 0,
            mastery: mastery ?? .unmastered
        )
    }
}
