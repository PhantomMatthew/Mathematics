import Foundation

/// 请求重试/退避策略（SYNC_PROTOCOL.md §12）。
///
/// 规则：
/// - 429 RATE_LIMITED：按响应 Retry-After 秒数退避（缺省回退到指数序列），上限 maxRateLimitRetries
/// - 5xx：指数退避 baseDelay→2×→4×…，封顶 maxDelay（5min），抖动 ±20%，上限 maxServerErrorRetries（3 次）
/// - 网络错误（transport）：立即重试 maxTransportRetries（1 次）
/// - 401 TOKEN_EXPIRED：由 APIClient 的 tokenRefresher 处理（刷新后原样重试一次），不在本策略内
/// - 400/402/404/409/410/413 及其余未单列 4xx（403/405/422 等）：不重试
///
/// sleep 与 jitter 可注入：单测用虚拟时钟记录退避序列，不真实等待。
/// sleep 为非抛出签名：取消不在这里消费，由调用方在 sleep 返回后
/// 查 `Task.isCancelled`/`Task.checkCancellation()` 终止重试循环。
public struct RetryPolicy: Sendable {

    /// 延迟实现（测试注入虚拟时钟）
    public var sleep: @Sendable (TimeInterval) async -> Void
    /// 抖动乘数，返回 [0.8, 1.2] 区间的因子（±20%）；测试注入固定值
    public var jitterFactor: @Sendable () -> Double

    /// 5xx 最大重试次数（§12：上限 3 次）
    public var maxServerErrorRetries: Int
    /// 429 最大重试次数
    public var maxRateLimitRetries: Int
    /// 网络错误最大重试次数（立即重试 1 次）
    public var maxTransportRetries: Int
    /// 指数退避基数（秒）
    public var baseDelay: TimeInterval
    /// 退避封顶（秒，§12：max 5min）
    public var maxDelay: TimeInterval
    /// 429 缺省 Retry-After 时的回退延迟（秒）
    public var defaultRateLimitDelay: TimeInterval

    public init(
        sleep: @escaping @Sendable (TimeInterval) async -> Void = RetryPolicy.defaultSleep,
        jitterFactor: @escaping @Sendable () -> Double = { Double.random(in: 0.8...1.2) },
        maxServerErrorRetries: Int = 3,
        maxRateLimitRetries: Int = 3,
        maxTransportRetries: Int = 1,
        baseDelay: TimeInterval = 1,
        maxDelay: TimeInterval = 300,
        defaultRateLimitDelay: TimeInterval = 5
    ) {
        self.sleep = sleep
        self.jitterFactor = jitterFactor
        self.maxServerErrorRetries = maxServerErrorRetries
        self.maxRateLimitRetries = maxRateLimitRetries
        self.maxTransportRetries = maxTransportRetries
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.defaultRateLimitDelay = defaultRateLimitDelay
    }

    /// 生产延迟：Task.sleep。非抛出签名——sleep 被中断（取消）时提前返回，
    /// 是否终止由调用方在 sleep 后查 Task.isCancelled 决定（见 APIClient.withRetries）。
    public static let defaultSleep: @Sendable (TimeInterval) async -> Void = { seconds in
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// 第 n 次 5xx 重试的退避（n 从 1 开始）：1s→2s→4s→…，封顶 + 抖动
    public func serverErrorDelay(retryIndex n: Int) -> TimeInterval {
        let exponential = baseDelay * pow(2.0, Double(max(0, n - 1)))
        return min(exponential, maxDelay) * jitterFactor()
    }

    /// 429 退避：优先 Retry-After，缺省回退指数序列
    public func rateLimitDelay(retryAfterSeconds: Int?, retryIndex n: Int) -> TimeInterval {
        if let retryAfterSeconds, retryAfterSeconds >= 0 {
            return TimeInterval(retryAfterSeconds)
        }
        return min(defaultRateLimitDelay * pow(2.0, Double(max(0, n - 1))), maxDelay) * jitterFactor()
    }
}
