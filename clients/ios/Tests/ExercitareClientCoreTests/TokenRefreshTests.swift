import Foundation
import Testing
@testable import ExercitareClientCore

/// token 刷新链路用例（§12 TOKEN_EXPIRED）：
/// 401 → /auth/refresh 换新令牌对（refresh 轮换）→ 写回 TokenStore → 原请求带新 token 重试一次。
/// endpoint 由 URLProtocol 桩模拟；各用例使用独立业务 path（swift-testing 并行安全）。
/// /auth/refresh 是固定路径且各用例 handler 行为不同，故本套件串行执行。
@Suite(.serialized)
struct TokenRefreshTests {

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func seedTokens(accessExpired: Bool = true) -> StoredTokens {
        StoredTokens(
            accessToken: "old-access",
            accessTokenExpiresAt: Self.now.addingTimeInterval(accessExpired ? -10 : 3600),
            refreshToken: "old-refresh",
            refreshTokenExpiresAt: Self.now.addingTimeInterval(2_592_000)
        )
    }

    /// 组装：InMemoryTokenStore + AuthSession + APIClient（401 刷新回调接 session）。
    /// refresh 端点期望收到的 refresh token 与返回行为由参数注入。
    private func makeClient(
        seed: StoredTokens?,
        refreshStatus: Int = 200,
        observedRefreshTokens: LockedBox<[String]>
    ) -> (client: APIClient, store: InMemoryTokenStore) {
        let store = InMemoryTokenStore(seed: seed)
        StubURLProtocol.setHandler(forPath: "/auth/refresh") { request in
            struct Body: Decodable {
                let refreshToken: String?
                enum CodingKeys: String, CodingKey { case refreshToken = "refresh_token" }
            }
            // URLProtocol 下 httpBody 常为空，需读 httpBodyStream
            let bodyData = request.httpBody ?? request.httpBodyStream.flatMap { stream -> Data? in
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buffer, maxLength: buffer.count)
                    if n <= 0 { break }
                    data.append(contentsOf: buffer[0..<n])
                }
                return data
            }
            let body = bodyData.flatMap { try? JSONDecoder().decode(Body.self, from: $0) }
            observedRefreshTokens.withLock { $0.append(body?.refreshToken ?? "") }
            if refreshStatus == 200 {
                return StubURLProtocolSupport.jsonResponse(
                    request, status: 200,
                    json: """
                    {"access_token":"new-access","access_token_ttl_s":3600,
                     "refresh_token":"new-refresh","refresh_token_ttl_s":2592000}
                    """
                )
            }
            return StubURLProtocolSupport.jsonResponse(
                request, status: refreshStatus, json: #"{"code":"TOKEN_EXPIRED"}"#
            )
        }

        final class Box: @unchecked Sendable { var client: APIClient? }
        let box = Box()
        let session = AuthSession(
            store: store,
            refresher: { refreshToken in
                guard let client = box.client else { throw AuthSession.SessionError.notLoggedIn }
                return try await client.refresh(refreshToken: refreshToken)
            },
            now: { Self.now }
        )
        let client = APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { await session.accessToken() },
            tokenRefresher: { try await session.refreshAfterUnauthorized() },
            retryPolicy: RetryPolicy(sleep: { _ in }, jitterFactor: { 1.0 })
        )
        box.client = client
        return (client, store)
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

    private func get(_ client: APIClient, path: String) async throws {
        _ = try await client.request(
            path: path, method: "GET",
            body: nil as APIClient.Empty?, authorized: true
        ) as APIClient.Empty
    }

    @Test("401 → refresh 轮换写回 → 原请求带新 access token 重试成功")
    func unauthorizedTriggersRefreshAndRetry() async throws {
        let refreshTokens = LockedBox<[String]>([])
        let meAuth = LockedBox<[String?]>([])
        StubURLProtocol.setHandler(forPath: "/t/refresh-ok") { request in
            meAuth.withLock { $0.append(request.value(forHTTPHeaderField: "Authorization")) }
            let isRetry = meAuth.get().count > 1
            if isRetry {
                return StubURLProtocolSupport.jsonResponse(request, status: 200, json: "{}")
            }
            return StubURLProtocolSupport.jsonResponse(
                request, status: 401, json: #"{"code":"TOKEN_EXPIRED"}"#
            )
        }
        let (client, store) = makeClient(seed: seedTokens(), observedRefreshTokens: refreshTokens)

        try await get(client, path: "/t/refresh-ok")

        #expect(refreshTokens.get() == ["old-refresh"], "refresh 端点收到旧 refresh token")
        #expect(meAuth.get().count == 2, "原请求 + 重试共两次")
        #expect(meAuth.get()[0] == nil, "access 已过期，首发不带 Authorization")
        #expect(meAuth.get()[1] == "Bearer new-access", "重试带刷新后的新 access token")

        // 轮换后的新令牌对（含新 refresh）已写回 TokenStore
        let saved = try store.load()
        #expect(saved?.accessToken == "new-access")
        #expect(saved?.refreshToken == "new-refresh", "轮换的新 refresh 必须写回，旧 refresh 已作废")
        #expect(saved?.accessTokenExpiresAt == Self.now.addingTimeInterval(3600))
    }

    @Test("refresh 被拒（旧 refresh 已轮换）：清空本地令牌并抛 refreshRejected")
    func refreshRejectedClearsTokens() async throws {
        let refreshTokens = LockedBox<[String]>([])
        StubURLProtocol.setHandler(forPath: "/t/refresh-rejected") { request in
            StubURLProtocolSupport.jsonResponse(
                request, status: 401, json: #"{"code":"TOKEN_EXPIRED"}"#
            )
        }
        let (client, store) = makeClient(
            seed: seedTokens(), refreshStatus: 401, observedRefreshTokens: refreshTokens
        )

        await #expect(throws: AuthSession.SessionError.refreshRejected) {
            try await get(client, path: "/t/refresh-rejected")
        }
        #expect(try store.load() == nil, "refresh 被拒后本地令牌作废，回登录页")
    }

    @Test("本地无 token：401 不发起 refresh 请求，直接抛 unauthorized")
    func noTokensNoRefreshCall() async throws {
        let refreshTokens = LockedBox<[String]>([])
        StubURLProtocol.setHandler(forPath: "/t/refresh-none") { request in
            StubURLProtocolSupport.jsonResponse(
                request, status: 401, json: #"{"code":"TOKEN_EXPIRED"}"#
            )
        }
        let (client, _) = makeClient(seed: nil, observedRefreshTokens: refreshTokens)

        await #expect(throws: APIClient.APIError.unauthorized(code: "TOKEN_EXPIRED")) {
            try await get(client, path: "/t/refresh-none")
        }
        #expect(refreshTokens.get().isEmpty, "无 token 时不得请求 /auth/refresh")
    }

    @Test("启动恢复：access 有效不刷新，过期 access 静默轮换写回")
    func restoreSessionRefreshesOnlyExpiredAccess() async throws {
        let calls = LockedBox<Int>(0)
        let refresher: AuthSession.Refresher = { _ in
            calls.withLock { $0 += 1 }
            return TokenPair(accessToken: "restored-access", accessTokenTTLS: 3600,
                             refreshToken: "restored-refresh", refreshTokenTTLS: 2_592_000)
        }
        let valid = AuthSession(store: InMemoryTokenStore(seed: seedTokens(accessExpired: false)),
                                refresher: refresher, now: { Self.now })
        #expect(await valid.restoreSession())
        #expect(calls.get() == 0)

        let store = InMemoryTokenStore(seed: seedTokens())
        let expired = AuthSession(store: store, refresher: refresher, now: { Self.now })
        #expect(await expired.restoreSession())
        #expect(calls.get() == 1)
        #expect(try store.load()?.accessToken == "restored-access")
        #expect(try store.load()?.refreshToken == "restored-refresh")
    }

    @Test("启动恢复：refresh 被拒清理会话，瞬时失败保留令牌")
    func restoreSessionFailureSemantics() async throws {
        let invalidations = LockedBox<Int>(0)
        let rejectedStore = InMemoryTokenStore(seed: seedTokens())
        let rejected = AuthSession(
            store: rejectedStore,
            refresher: { _ in throw APIClient.APIError.unauthorized(code: "TOKEN_EXPIRED") },
            now: { Self.now },
            onSessionInvalidated: { invalidations.withLock { $0 += 1 } }
        )
        let rejectedResult = await rejected.restoreSession()
        #expect(!rejectedResult)
        #expect(try rejectedStore.load() == nil)
        #expect(invalidations.get() == 1)

        let transientStore = InMemoryTokenStore(seed: seedTokens())
        let transient = AuthSession(
            store: transientStore,
            refresher: { _ in throw APIClient.APIError.transport("offline") },
            now: { Self.now }
        )
        let transientResult = await transient.restoreSession()
        #expect(!transientResult)
        #expect(try transientStore.load()?.refreshToken == "old-refresh")
        #expect(invalidations.get() == 1)
    }

    @Test("启动判定：有 token 且未过期 → isLoggedIn；过期/无 token → false")
    func startupLoginDecision() async {
        let noop: AuthSession.Refresher = { _ in throw AuthSession.SessionError.notLoggedIn }
        let valid = await AuthSession(store: InMemoryTokenStore(seed: seedTokens(accessExpired: false)),
                                      refresher: noop, now: { Self.now }).isLoggedIn
        let expired = await AuthSession(store: InMemoryTokenStore(seed: seedTokens(accessExpired: true)),
                                        refresher: noop, now: { Self.now }).isLoggedIn
        let empty = await AuthSession(store: InMemoryTokenStore(),
                                      refresher: noop, now: { Self.now }).isLoggedIn
        #expect(valid)
        #expect(!expired)
        #expect(!empty)
    }
}
