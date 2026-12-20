import Foundation

/// 认证会话（actor）：token 的读取、登录写入、401 后的刷新轮换。
///
/// 与 APIClient 的接法：
/// - `accessToken()` 作为 `tokenProvider` 注入（每个请求取当前 access token）
/// - `refreshAfterUnauthorized()` 作为 `tokenRefresher` 注入（401 → 刷新一次并重试，
///   SYNC_PROTOCOL.md §12 TOKEN_EXPIRED 行）
///
/// 刷新语义（openapi.yaml /auth/refresh）：refresh token 轮换——成功后旧的
/// refresh_token 立即作废，必须把新令牌对写回 TokenStore，否则下次刷新必失败。
/// 并发 401 只触发一次真实刷新（后续调用复用同一 Task）。
public actor AuthSession {

    /// 刷新端点抽象：传入当前 refresh_token，返回新令牌对。
    /// 生产实现是 APIClient.refresh；测试注入桩。
    public typealias Refresher = @Sendable (_ refreshToken: String) async throws -> TokenPair

    /// 会话失效回调：refresh 被拒（本地 refresh 过期或服务端判失效）清空令牌后触发，
    /// App 层据此走统一登出清理路径并回登录页（C7：否则用户卡在假登录态，请求静默失败）。
    public typealias InvalidationHandler = @Sendable () async -> Void

    public enum SessionError: Error, Equatable {
        /// 本地无 refresh token（未登录/已登出）
        case notLoggedIn
        /// 服务端判定 refresh token 失效（已轮换/已吊销/已过期），需重新登录
        case refreshRejected
    }

    private let store: TokenStore
    private let refresher: Refresher
    private let now: @Sendable () -> Date
    private let onSessionInvalidated: InvalidationHandler?
    /// 进行中的刷新（并发合并）
    private var refreshTask: Task<TokenPair, Error>?

    public init(
        store: TokenStore,
        refresher: @escaping Refresher,
        now: @escaping @Sendable () -> Date = { Date() },
        onSessionInvalidated: InvalidationHandler? = nil
    ) {
        self.store = store
        self.refresher = refresher
        self.now = now
        self.onSessionInvalidated = onSessionInvalidated
    }

    // MARK: - 状态查询

    /// 当前 access token（未过期才返回；读取本身不刷新，刷新由 401 或启动恢复路径触发）。
    public func accessToken(leeway: TimeInterval = 60) -> String? {
        guard let tokens = try? store.load(),
              tokens.isAccessValid(now: now(), leeway: leeway) else {
            return nil
        }
        return tokens.accessToken
    }

    /// 启动判定：有 token 且未过期 → 直接进首页；否则登录页。
    public var isLoggedIn: Bool {
        accessToken() != nil
    }

    /// 启动恢复：access 过期但 refresh 有效时静默轮换；瞬时失败保留本地令牌。
    public func restoreSession() async -> Bool {
        if accessToken() != nil { return true }
        do {
            return try await refreshAfterUnauthorized() != nil
        } catch {
            return false
        }
    }

    // MARK: - 登录 / 登出

    /// 登录成功：令牌对写入 TokenStore
    public func didLogin(pair: TokenPair) throws {
        try store.save(StoredTokens(pair: pair, now: now()))
    }

    /// 登出：本地清除（服务端吊销由调用方先走 /auth/logout）
    public func logout() throws {
        try store.clear()
    }

    // MARK: - 401 刷新（轮换写回，并发合并）

    /// 401 后由 APIClient 回调：用本地 refresh token 换新令牌对并写回，
    /// 返回新 access token 供原请求重试一次。
    /// - Returns: 新 access token；本地无 token 时返回 nil（调用方放弃重试）
    /// - Throws: SessionError.refreshRejected（refresh 被服务端拒绝，已清空本地令牌）
    public func refreshAfterUnauthorized() async throws -> String? {
        if let task = refreshTask {
            return try await task.value.accessToken
        }
        guard let tokens = try? store.load() else { return nil }
        guard tokens.isRefreshValid(now: now()) else {
            await invalidateSession()
            throw SessionError.refreshRejected
        }

        let task = Task { try await refresher(tokens.refreshToken) }
        refreshTask = task
        defer { refreshTask = nil }

        let pair: TokenPair
        do {
            pair = try await task.value
        } catch {
            // refresh 被拒（旧 refresh 已轮换/吊销）：本地令牌作废，回登录页
            if case APIClient.APIError.unauthorized = error {
                await invalidateSession()
                throw SessionError.refreshRejected
            }
            throw error
        }
        // 轮换：新 access + 新 refresh 一起写回（旧 refresh 已作废）
        let updated = StoredTokens(pair: pair, now: now())
        try store.save(updated)
        return updated.accessToken
    }

    /// 会话失效：清本地令牌并通知 App 层（统一登出清理 + 回登录页）
    private func invalidateSession() async {
        try? store.clear()
        await onSessionInvalidated?()
    }
}
