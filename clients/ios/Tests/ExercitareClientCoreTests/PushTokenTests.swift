import Foundation
import Testing
@testable import ExercitareClientCore

@Suite(.serialized)
struct PushTokenTests {
    private func makeClient() -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" }
        )
    }

    @Test("注册推送令牌：PUT 契约与 204")
    func registerToken() async throws {
        let deviceID = UUID()
        let observed = TokenRefreshTests.LockedBox<(method: String?, body: Data?)?>(nil)
        StubURLProtocol.setHandler(forPath: "/notifications/push-token") { request in
            observed.withLock { $0 = (request.httpMethod, StubURLProtocolSupport.bodyData(request)) }
            return StubURLProtocolSupport.jsonResponse(request, status: 204, json: "")
        }

        try await makeClient().registerPushToken(deviceID: deviceID, platform: .ios, token: "apns-token")

        let seen = observed.get()
        #expect(seen?.method == "PUT")
        let body = try #require(seen?.body)
        let value = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(value["device_id"] == .string(deviceID.uuidString))
        #expect(value["platform"] == .string("ios"))
        #expect(value["token"] == .string("apns-token"))
    }

    @Test("注销推送令牌：DELETE 查询参数与 204")
    func unregisterToken() async throws {
        let deviceID = UUID()
        let observed = TokenRefreshTests.LockedBox<(method: String?, query: String?)?>(nil)
        StubURLProtocol.setHandler(forPath: "/notifications/push-token") { request in
            observed.withLock { $0 = (request.httpMethod, request.url?.query) }
            return StubURLProtocolSupport.jsonResponse(request, status: 204, json: "")
        }

        try await makeClient().unregisterPushToken(deviceID: deviceID, platform: .ios)

        let seen = observed.get()
        #expect(seen?.method == "DELETE")
        #expect(seen?.query?.contains("device_id=\(deviceID.uuidString.lowercased())") == true)
        #expect(seen?.query?.contains("platform=ios") == true)
    }
}
