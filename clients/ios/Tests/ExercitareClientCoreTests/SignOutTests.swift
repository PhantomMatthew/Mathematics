import Foundation
import GRDB
import Testing
@testable import ExercitareClientCore

/// 会话生命周期用例（C7）：
/// ① AuthSession refresh 被拒 → 会话失效事件 → SignOutCoordinator 统一清理 → 登录态翻转；
/// ② 手动登出先吊销服务端 refresh_token，随后走同一清理路径；
/// ③ resetAll 存储层验收：全部业务/同步表清空 + 游标归零（换号不串数据）。
struct SignOutTests {

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("注销失败或取消保留会话和本地数据，成功后复用清理且不请求 logout")
    func deleteAccountOnlyCleansAfterConfirmationByServer() async throws {
        for outcome in ["success", "failure", "cancel"] {
            let tokenStore = InMemoryTokenStore(seed: seedTokens())
            let store = try GRDBLocalStore.makeInMemory()
            try await store.setCursor(42, for: .userData)
            let events = LockedBox<[String]>([])
            let session = AuthSession(
                store: tokenStore,
                refresher: { _ in throw URLError(.notConnectedToInternet) },
                now: { Self.now }
            )
            let coordinator = SignOutCoordinator(
                session: session,
                store: store,
                serverLogout: { events.withLock { $0.append("logout") } },
                serverDeleteAccount: {
                    events.withLock { $0.append("delete") }
                    if outcome == "failure" { throw URLError(.notConnectedToInternet) }
                    if outcome == "cancel" { throw CancellationError() }
                },
                beforeCleanup: { events.withLock { $0.append("stopSync") } },
                onSignedOut: { events.withLock { $0.append("signedOut") } }
            )
            do {
                try await coordinator.deleteAccount()
                #expect(outcome == "success")
            } catch {
                #expect(outcome != "success")
            }
            if outcome == "success" {
                #expect(try tokenStore.load() == nil)
                #expect(try await store.cursor(for: .userData) == 0)
                #expect(events.get() == ["delete", "stopSync", "signedOut"])
            } else {
                #expect(try tokenStore.load() != nil)
                #expect(try await store.cursor(for: .userData) == 42)
                #expect(events.get() == ["delete"])
            }
        }
    }

    final class LockedBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        func withLock(_ body: (inout Value) -> Void) {
            lock.lock()
            body(&value)
            lock.unlock()
        }
        func get() -> Value {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    final class SignOutBox: @unchecked Sendable { var coordinator: SignOutCoordinator? }

    private func seedTokens(refreshValid: Bool = true) -> StoredTokens {
        StoredTokens(
            accessToken: "old-access",
            accessTokenExpiresAt: Self.now.addingTimeInterval(-10),
            refreshToken: "old-refresh",
            refreshTokenExpiresAt: Self.now.addingTimeInterval(refreshValid ? 2_592_000 : -10)
        )
    }

    /// 组装：AuthSession（refresh 被拒桩）→ 失效回调 → SignOutCoordinator → 登录态记录。
    /// 与 LiveServices.live 的接线同构（box 回填协调器）。
    private func makeSessionAndCoordinator(
        tokenStore: InMemoryTokenStore,
        store: GRDBLocalStore,
        serverLogoutCalls: LockedBox<Int>? = nil,
        pushTokenCleanupCalls: LockedBox<Int>? = nil
    ) -> (session: AuthSession, coordinator: SignOutCoordinator, loggedIn: LockedBox<Bool>) {
        let loggedIn = LockedBox(true)
        let signOutBox = SignOutBox()
        let session = AuthSession(
            store: tokenStore,
            refresher: { _ in throw APIClient.APIError.unauthorized(code: "TOKEN_EXPIRED") },
            now: { Self.now },
            onSessionInvalidated: { await signOutBox.coordinator?.sessionInvalidated() }
        )
        let coordinator = SignOutCoordinator(
            session: session,
            store: store,
            serverLogout: { serverLogoutCalls?.withLock { $0 += 1 } },
            pushTokenCleanup: { pushTokenCleanupCalls?.withLock { $0 += 1 } },
            onSignedOut: { loggedIn.withLock { $0 = false } }
        )
        signOutBox.coordinator = coordinator
        return (session, coordinator, loggedIn)
    }

    // MARK: - ① 会话失效事件 → 登录态翻转

    @Test("refresh 被服务端拒：失效事件触发统一登出——登录态翻转 + token 清除 + 本地库归零")
    func refreshRejectedTriggersSignOut() async throws {
        let tokenStore = InMemoryTokenStore(seed: seedTokens())
        let store = try GRDBLocalStore.makeInMemory()
        try await store.setCursor(42, for: .userData)
        let (session, _, loggedIn) = makeSessionAndCoordinator(tokenStore: tokenStore, store: store)

        await #expect(throws: AuthSession.SessionError.refreshRejected) {
            try await session.refreshAfterUnauthorized()
        }
        #expect(try tokenStore.load() == nil, "会话失效后本地令牌作废")
        #expect(try await store.cursor(for: .userData) == 0, "登出清理把游标归零")
        #expect(loggedIn.get() == false, "失效事件必须翻转登录态（否则卡在假登录态）")
    }

    @Test("本地 refresh 已过期（无服务端往返）：同样触发失效事件与登录态翻转")
    func localRefreshExpiredTriggersSignOut() async throws {
        let tokenStore = InMemoryTokenStore(seed: seedTokens(refreshValid: false))
        let store = try GRDBLocalStore.makeInMemory()
        let (session, _, loggedIn) = makeSessionAndCoordinator(tokenStore: tokenStore, store: store)

        await #expect(throws: AuthSession.SessionError.refreshRejected) {
            try await session.refreshAfterUnauthorized()
        }
        #expect(try tokenStore.load() == nil)
        #expect(loggedIn.get() == false)
    }

    // MARK: - ② 手动登出共用同一清理路径

    @Test("手动登出：先吊销服务端 refresh_token 再走同一清理；会话失效路径不再吊销")
    func manualLogoutRevokesThenCleans() async throws {
        let tokenStore = InMemoryTokenStore(seed: seedTokens())
        let store = try GRDBLocalStore.makeInMemory()
        let serverLogoutCalls = LockedBox(0)
        let pushTokenCleanupCalls = LockedBox(0)
        let (_, coordinator, loggedIn) = makeSessionAndCoordinator(
            tokenStore: tokenStore, store: store, serverLogoutCalls: serverLogoutCalls,
            pushTokenCleanupCalls: pushTokenCleanupCalls
        )

        await coordinator.manualLogout()
        #expect(pushTokenCleanupCalls.get() == 1, "手动登出须先注销当前设备的推送令牌")
        #expect(serverLogoutCalls.get() == 1, "手动登出须调 /auth/logout 吊销 refresh_token")
        #expect(try tokenStore.load() == nil)
        #expect(loggedIn.get() == false)

        // 会话失效自动登出：refresh 已被服务端判失效，不再重复吊销
        await coordinator.sessionInvalidated()
        #expect(serverLogoutCalls.get() == 1)
    }

    // MARK: - ③ resetAll 存储层验收

    @Test("resetAll：业务表/上行队列/快照/sync_state 全部清空，游标归零")
    func resetAllWipesEverything() async throws {
        let store = try GRDBLocalStore.makeInMemory()
        try await store.dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO sync_state (scope, cursor) VALUES ('user_data', 7), ('review_data', 8), ('practice_data', 9), ('catalog', 10)
                """)
            for table in ["mistakes", "tags", "review_plans", "review_logs",
                          "practice_sets", "practice_attempts",
                          "subjects", "knowledge_points", "knowledge_edges", "curricula", "kp_mappings"] {
                try db.execute(
                    sql: "INSERT INTO \(table) (id, payload) VALUES (?, '{}')",
                    arguments: [UUID().uuidString.lowercased()]
                )
            }
            try db.execute(sql: """
                INSERT INTO mutations (mutation_id, scope, entity_type, entity_id, op, client_updated_at, status)
                VALUES (?, 'user_data', 'mistake', ?, 'create', '2026-10-01T00:00:00+08:00', 'PENDING')
                """, arguments: [UUID().uuidString.lowercased(), UUID().uuidString.lowercased()])
            try db.execute(sql: """
                INSERT INTO local_snapshots (entity_type, entity_id, payload, overwritten_by_seq, created_at)
                VALUES ('mistake', ?, '{}', 1, '2026-10-01T00:00:00+08:00')
                """, arguments: [UUID().uuidString.lowercased()])
        }

        try await store.resetAll()

        let tables = ["mistakes", "tags", "review_plans", "review_logs",
                      "practice_sets", "practice_attempts",
                      "subjects", "knowledge_points", "knowledge_edges", "curricula", "kp_mappings",
                      "mutations", "local_snapshots", "sync_state"]
        for table in tables {
            let count = try await store.dbQueue.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)")
            }
            #expect(count == 0, "\(table) 必须清空（换号隐私边界）")
        }
        for scope in SyncScope.allCases {
            #expect(try await store.cursor(for: scope) == 0, "\(scope.rawValue) 游标归零")
        }
    }

    @Test("登出先停止同步，再注销推送和吊销会话")
    func signOutStopsSyncBeforeRemoteCleanup() async throws {
        let tokenStore = InMemoryTokenStore(seed: seedTokens())
        let store = try GRDBLocalStore.makeInMemory()
        let session = AuthSession(
            store: tokenStore,
            refresher: { _ in
                TokenPair(
                    accessToken: "new-access", accessTokenTTLS: 1800,
                    refreshToken: "new-refresh", refreshTokenTTLS: 3600
                )
            }
        )
        let events = LockedBox<[String]>([])
        let coordinator = SignOutCoordinator(
            session: session,
            store: store,
            serverLogout: { events.withLock { $0.append("logout") } },
            pushTokenCleanup: { events.withLock { $0.append("push") } },
            beforeCleanup: { events.withLock { $0.append("stop-sync") } },
            onSignedOut: { events.withLock { $0.append("signedout") } }
        )

        await coordinator.manualLogout()
        #expect(events.get() == ["stop-sync", "push", "logout", "signedout"])

        events.withLock { $0.removeAll() }
        await coordinator.sessionInvalidated()
        #expect(events.get() == ["stop-sync", "signedout"])
    }
}
