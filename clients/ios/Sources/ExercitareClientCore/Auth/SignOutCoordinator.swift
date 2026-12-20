import Foundation

/// 登出清理协调器（C7）：手动登出（设置页「退出登录」）与会话失效自动登出
/// （AuthSession refresh 被拒）共用同一清理路径。
///
/// 清理顺序：
/// 0. 取消并等待旧同步，防止迟到的响应在清库后重新写入
/// 1. 仅手动登出：先尽力注销推送令牌，再调 /auth/logout 吊销 refresh_token
///    （失败不阻断本地清理；会话失效路径跳过——refresh 已被服务端判定失效）
/// 2. AuthSession.logout 清 Keychain 令牌（幂等）
/// 3. LocalStore.resetAll 清空本地库 + sync 游标归零（隐私边界：换号不得串数据）
/// 4. 通知 App 层翻转登录态（RootView 回登录页）
public actor SignOutCoordinator {

    /// 登录态翻转回调（App 层注入置 isLoggedIn=false；线程/actor 语义由注入方保证）
    public typealias StateHandler = @Sendable () async -> Void

    private let session: AuthSession
    private let store: LocalStore
    private let serverLogout: (@Sendable () async throws -> Void)?
    private let serverDeleteAccount: (@Sendable () async throws -> Void)?
    private let pushTokenCleanup: StateHandler?
    private let beforeCleanup: StateHandler?
    private let onSignedOut: StateHandler

    public init(
        session: AuthSession,
        store: LocalStore,
        serverLogout: (@Sendable () async throws -> Void)? = nil,
        serverDeleteAccount: (@Sendable () async throws -> Void)? = nil,
        pushTokenCleanup: StateHandler? = nil,
        beforeCleanup: StateHandler? = nil,
        onSignedOut: @escaping StateHandler
    ) {
        self.session = session
        self.store = store
        self.serverLogout = serverLogout
        self.serverDeleteAccount = serverDeleteAccount
        self.pushTokenCleanup = pushTokenCleanup
        self.beforeCleanup = beforeCleanup
        self.onSignedOut = onSignedOut
    }

    /// 手动登出（设置页「退出登录」）
    public func manualLogout() async {
        await beforeCleanup?()
        await pushTokenCleanup?()
        try? await serverLogout?()
        await performSignOut()
    }

    public func deleteAccount() async throws {
        guard let serverDeleteAccount else { throw URLError(.unsupportedURL) }
        try await serverDeleteAccount()
        await beforeCleanup?()
        await performSignOut()
    }

    /// 会话失效自动登出（AuthSession onSessionInvalidated 回调）
    public func sessionInvalidated() async {
        await beforeCleanup?()
        await performSignOut()
    }

    private func performSignOut() async {
        try? await session.logout()
        try? await store.resetAll()
        await onSignedOut()
    }
}
