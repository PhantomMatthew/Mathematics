import Foundation
import Testing
@testable import ExercitareClientCore

/// 注销冷静期恢复链路用例（openapi.yaml /auth/login 409 + confirm_restore）：
/// 已注销号码在冷静期（15 天）内登录 → 409 ACCOUNT_COOLING（message 含剩余天数，
/// 验证码不消费）→ 用户确认后以同一验证码带 confirm_restore=true 重试 → 恢复并返回 TokenPair。
/// /auth/login 是固定路径且各用例 handler 行为不同，故本套件串行执行。
@Suite(.serialized)
struct LoginCoolingTests {

    private struct LoginBody: Decodable {
        let phone: String?
        let code: String?
        let deviceID: String?
        let confirmRestore: Bool?
        enum CodingKeys: String, CodingKey {
            case phone, code
            case deviceID = "device_id"
            case confirmRestore = "confirm_restore"
        }
    }

    private func makeClient() -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            retryPolicy: RetryPolicy(sleep: { _ in }, jitterFactor: { 1.0 })
        )
    }

    private func decodeBody(_ request: URLRequest) -> LoginBody? {
        StubURLProtocolSupport.bodyData(request).flatMap {
            try? JSONDecoder().decode(LoginBody.self, from: $0)
        }
    }

    @Test("409 + ACCOUNT_COOLING 扁平包络 → accountCooling，message 原文保留（含剩余天数）")
    func coolingEnvelopeMapsToAccountCooling() async throws {
        StubURLProtocol.setHandler(forPath: "/auth/login") { request in
            StubURLProtocolSupport.jsonResponse(
                request, status: 409,
                json: #"{"code":"ACCOUNT_COOLING","message":"账号在注销冷静期（剩余 7 天），确认后将恢复原账号","request_id":"req-1"}"#
            )
        }
        await #expect(
            throws: APIClient.APIError.accountCooling(message: "账号在注销冷静期（剩余 7 天），确认后将恢复原账号")
        ) {
            _ = try await makeClient().login(phone: "13800000000", code: "1234")
        }
    }

    @Test("409 但非 ACCOUNT_COOLING → 仍是通用 conflict")
    func otherConflictUnchanged() async throws {
        StubURLProtocol.setHandler(forPath: "/auth/login") { request in
            StubURLProtocolSupport.jsonResponse(
                request, status: 409, json: #"{"code":"DEVICE_LIMIT","request_id":"req-2"}"#
            )
        }
        await #expect(throws: APIClient.APIError.conflict(code: "DEVICE_LIMIT")) {
            _ = try await makeClient().login(phone: "13800000000", code: "1234")
        }
    }

    @Test("confirm_restore 请求体透传：缺省 false，置 true 时原样上行")
    func confirmRestorePassthrough() async throws {
        let observed = TokenRefreshTests.LockedBox<[Bool?]>([])
        StubURLProtocol.setHandler(forPath: "/auth/login") { request in
            observed.withLock { $0.append(
                StubURLProtocolSupport.bodyData(request).flatMap {
                    try? JSONDecoder().decode(LoginBody.self, from: $0)
                }?.confirmRestore
            ) }
            return StubURLProtocolSupport.jsonResponse(
                request, status: 200,
                json: """
                {"access_token":"a","access_token_ttl_s":3600,
                 "refresh_token":"r","refresh_token_ttl_s":2592000}
                """
            )
        }
        let client = makeClient()
        _ = try await client.login(phone: "13800000000", code: "1234")
        _ = try await client.login(phone: "13800000000", code: "1234", confirmRestore: true)
        #expect(observed.get() == [false, true], "缺省 false、确认恢复 true 均须透传到请求体")
    }

    @Test("恢复成功路径：409 → 同一验证码带 confirm_restore=true 重试 → 返回令牌对")
    func coolingThenConfirmRestoreSucceeds() async throws {
        let observed = TokenRefreshTests.LockedBox<[(code: String?, confirmRestore: Bool?)]>([])
        StubURLProtocol.setHandler(forPath: "/auth/login") { request in
            let body = StubURLProtocolSupport.bodyData(request).flatMap {
                try? JSONDecoder().decode(LoginBody.self, from: $0)
            }
            observed.withLock { $0.append((code: body?.code, confirmRestore: body?.confirmRestore)) }
            if body?.confirmRestore == true {
                // 用户确认恢复：恢复账号并正常返回令牌对
                return StubURLProtocolSupport.jsonResponse(
                    request, status: 200,
                    json: """
                    {"access_token":"restored-access","access_token_ttl_s":3600,
                     "refresh_token":"restored-refresh","refresh_token_ttl_s":2592000}
                    """
                )
            }
            return StubURLProtocolSupport.jsonResponse(
                request, status: 409,
                json: #"{"code":"ACCOUNT_COOLING","message":"账号在注销冷静期（剩余 12 天）","request_id":"req-3"}"#
            )
        }
        let client = makeClient()

        // 第一次：冷静期信号（验证码未被消费）
        await #expect(throws: APIClient.APIError.accountCooling(message: "账号在注销冷静期（剩余 12 天）")) {
            _ = try await client.login(phone: "13800000000", code: "5678")
        }
        // 第二次：同一验证码 + confirm_restore=true → 恢复成功
        let pair = try await client.login(phone: "13800000000", code: "5678", confirmRestore: true)

        #expect(pair.accessToken == "restored-access")
        #expect(pair.refreshToken == "restored-refresh")
        let calls = observed.get()
        #expect(calls.count == 2)
        #expect(calls[0].code == "5678" && calls[1].code == "5678", "重试复用同一验证码（冷静期信号不消费验证码）")
        #expect(calls[0].confirmRestore == false && calls[1].confirmRestore == true)
    }
}
