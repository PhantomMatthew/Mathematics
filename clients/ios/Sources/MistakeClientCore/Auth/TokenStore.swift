import Foundation

/// 端内持久化的令牌对（含推算出的过期时刻）。
/// 与 openapi.yaml TokenPair 的差异：TTL 秒数在写入时折算为绝对过期时间，
/// 避免跨启动的相对时间歧义。
public struct StoredTokens: Codable, Hashable, Sendable {
    public var accessToken: String
    public var accessTokenExpiresAt: Date
    public var refreshToken: String
    public var refreshTokenExpiresAt: Date

    public init(
        accessToken: String,
        accessTokenExpiresAt: Date,
        refreshToken: String,
        refreshTokenExpiresAt: Date
    ) {
        self.accessToken = accessToken
        self.accessTokenExpiresAt = accessTokenExpiresAt
        self.refreshToken = refreshToken
        self.refreshTokenExpiresAt = refreshTokenExpiresAt
    }

    /// 由服务端 TokenPair 折算（now 由调用方注入，便于测试）
    public init(pair: TokenPair, now: Date) {
        self.init(
            accessToken: pair.accessToken,
            accessTokenExpiresAt: now.addingTimeInterval(TimeInterval(pair.accessTokenTTLS)),
            refreshToken: pair.refreshToken,
            refreshTokenExpiresAt: now.addingTimeInterval(TimeInterval(pair.refreshTokenTTLS))
        )
    }

    /// access token 是否仍有效（leeway 提前量，默认提前 60s 视为过期）
    public func isAccessValid(now: Date, leeway: TimeInterval = 60) -> Bool {
        now.addingTimeInterval(leeway) < accessTokenExpiresAt
    }

    public func isRefreshValid(now: Date, leeway: TimeInterval = 60) -> Bool {
        now.addingTimeInterval(leeway) < refreshTokenExpiresAt
    }
}

/// token 持久化抽象：生产实现为 KeychainTokenStore，测试用 InMemoryTokenStore。
public protocol TokenStore: Sendable {
    func load() throws -> StoredTokens?
    func save(_ tokens: StoredTokens) throws
    func clear() throws
}

/// 内存实现（单测 / Preview）。NSLock 保护，跨线程访问无数据竞争。
public final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: StoredTokens?

    public init(seed: StoredTokens? = nil) {
        self.tokens = seed
    }

    public func load() throws -> StoredTokens? {
        lock.lock()
        defer { lock.unlock() }
        return tokens
    }

    public func save(_ tokens: StoredTokens) throws {
        lock.lock()
        defer { lock.unlock() }
        self.tokens = tokens
    }

    public func clear() throws {
        lock.lock()
        defer { lock.unlock() }
        tokens = nil
    }
}
