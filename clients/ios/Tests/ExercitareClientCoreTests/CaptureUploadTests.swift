import Foundation
import Testing
@testable import ExercitareClientCore

/// 录入链路的 API 用例（openapi.yaml /uploads/sts + /mistakes/{id}/confirm-ocr）：
/// STS 申请解码 / 直传 PUT 方法与头 / 重试退避复用 / confirmOCR 请求体与响应解码。
/// /uploads/sts 是固定路径且各用例 handler 不同，故本套件串行执行。
@Suite(.serialized)
struct CaptureUploadTests {

    private func makeClient(token: String? = "access-token") -> (APIClient, SleepRecorder) {
        let recorder = SleepRecorder()
        let client = APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { token },
            retryPolicy: RetryPolicy(sleep: { recorder.sleep($0) }, jitterFactor: { 1.0 })
        )
        return (client, recorder)
    }

    @Test("requestSTS：请求体 purpose/file_ext + 响应 snake_case 解码")
    func requestSTSDecodes() async throws {
        let observed = TokenRefreshTests.LockedBox<(method: String?, auth: String?, body: Data?)?>(nil)
        StubURLProtocol.setHandler(forPath: "/uploads/sts") { request in
            observed.withLock {
                $0 = (request.httpMethod,
                      request.value(forHTTPHeaderField: "Authorization"),
                      StubURLProtocolSupport.bodyData(request))
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: """
            {
              "endpoint": "http://localhost:9080/uploads/local",
              "bucket": "mistake-dev",
              "object_key": "user-1/2026-10/abc.jpg",
              "credential": {"method": "PUT", "url": "https://stub.local/uploads/local/abc.jpg"},
              "expires_at": "2026-10-10T12:00:00Z"
            }
            """)
        }
        let (client, _) = makeClient()

        let sts = try await client.requestSTS(purpose: "mistake_image", fileExt: "jpg")

        #expect(sts.endpoint == "http://localhost:9080/uploads/local")
        #expect(sts.bucket == "mistake-dev")
        #expect(sts.objectKey == "user-1/2026-10/abc.jpg")
        #expect(sts.credential.method == "PUT")
        #expect(sts.credential.url == "https://stub.local/uploads/local/abc.jpg")
        #expect(sts.expiresAt != nil, "expires_at 解码为 Date")

        let seen = observed.get()
        #expect(seen?.method == "POST")
        #expect(seen?.auth == "Bearer access-token")
        let bodyText = seen?.body.flatMap { String(decoding: $0, as: UTF8.self) } ?? ""
        #expect(bodyText.contains("\"purpose\":\"mistake_image\""))
        #expect(bodyText.contains("\"file_ext\":\"jpg\""))
    }

    @Test("uploadToSTS：绝对 URL PUT，带 Authorization 与 Content-Type，二进制 body 原样")
    func uploadToSTSMethodAndHeaders() async throws {
        let observed = TokenRefreshTests.LockedBox<(method: String?, auth: String?, contentType: String?, body: Data?)?>(nil)
        StubURLProtocol.setHandler(forPath: "/uploads/local/put-ok.jpg") { request in
            observed.withLock {
                $0 = (request.httpMethod,
                      request.value(forHTTPHeaderField: "Authorization"),
                      request.value(forHTTPHeaderField: "Content-Type"),
                      StubURLProtocolSupport.bodyData(request))
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: "{}")
        }
        let (client, _) = makeClient()
        let payload = Data([0xFF, 0xD8, 0xFF, 0x00, 0x42])

        try await client.uploadToSTS(
            url: URL(string: "https://stub.local/uploads/local/put-ok.jpg")!,
            data: payload, contentType: "image/jpeg"
        )

        let seen = observed.get()
        #expect(seen?.method == "PUT")
        #expect(seen?.auth == "Bearer access-token")
        #expect(seen?.contentType == "image/jpeg")
        #expect(seen?.body == payload, "二进制 body 原样直传")
    }

    @Test("uploadToSTS：5xx 退避重试（§12），4xx 直接抛不重试")
    func uploadToSTSRetrySemantics() async throws {
        // 5xx 一次后成功：退避 1 次
        let attempts5xx = TokenRefreshTests.LockedBox(0)
        StubURLProtocol.setHandler(forPath: "/uploads/local/flaky.png") { request in
            attempts5xx.withLock { $0 += 1 }
            if attempts5xx.get() == 1 {
                return StubURLProtocolSupport.jsonResponse(request, status: 500, json: #"{"code":"INTERNAL"}"#)
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: "{}")
        }
        let (client, recorder) = makeClient()
        try await client.uploadToSTS(
            url: URL(string: "https://stub.local/uploads/local/flaky.png")!,
            data: Data([0x89]), contentType: "image/png"
        )
        #expect(attempts5xx.get() == 2)
        #expect(recorder.recorded == [1.0], "5xx 指数退避基数 1s（jitter 固定 1.0）")

        // 400（凭证过期/参数错）：直接抛 badRequest，不重试
        let attempts4xx = TokenRefreshTests.LockedBox(0)
        StubURLProtocol.setHandler(forPath: "/uploads/local/expired.png") { request in
            attempts4xx.withLock { $0 += 1 }
            return StubURLProtocolSupport.jsonResponse(request, status: 400, json: #"{"code":"STS_EXPIRED"}"#)
        }
        await #expect(throws: APIClient.APIError.badRequest(code: "STS_EXPIRED", message: nil)) {
            try await client.uploadToSTS(
                url: URL(string: "https://stub.local/uploads/local/expired.png")!,
                data: Data([0x89]), contentType: "image/png"
            )
        }
        #expect(attempts4xx.get() == 1, "4xx 不重试")
    }

    @Test("uploadToSTS：S3 预签名 URL（X-Amz-Signature）不附 Authorization（双鉴权会被 MinIO/S3 拒绝）")
    func uploadToSTSPresignedSkipsBearer() async throws {
        let observed = TokenRefreshTests.LockedBox<String??>(nil)
        StubURLProtocol.setHandler(forPath: "/mistakes/u1/2026-10/abc.jpg") { request in
            observed.withLock { $0 = request.value(forHTTPHeaderField: "Authorization") }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: "{}")
        }
        let (client, _) = makeClient()
        try await client.uploadToSTS(
            url: URL(string: "https://stub.local/mistakes/u1/2026-10/abc.jpg?X-Amz-Signature=abc123&X-Amz-Expires=900")!,
            data: Data([0x89]), contentType: "image/png"
        )
        #expect(observed.get()! == nil, "预签名 URL 不应携带 Authorization 头")
    }

    @Test("uploadToSTS：非白名单 host 拒绝附 Bearer（M4），请求不发出")
    func uploadToSTSRejectsUntrustedHost() async throws {
        let (client, _) = makeClient()
        await #expect(throws: APIClient.APIError.untrustedUploadHost("evil.example.com")) {
            try await client.uploadToSTS(
                url: URL(string: "https://evil.example.com/uploads/x.jpg")!,
                data: Data([0x89]), contentType: "image/jpeg"
            )
        }
    }

    @Test("uploadToSTS：白名单扩展域（对象存储域）允许附 Bearer（M4）")
    func uploadToSTSAllowsConfiguredUploadHost() async throws {
        let observed = TokenRefreshTests.LockedBox<String??>(nil)
        StubURLProtocol.setHandler(forPath: "/mistakes/u1/put.jpg") { request in
            observed.withLock { $0 = request.value(forHTTPHeaderField: "Authorization") }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: "{}")
        }
        var config = APIClient.Configuration(baseURL: URL(string: "https://stub.local")!, deviceID: UUID())
        config.allowedUploadHosts = ["oss.example.com"]
        let client = APIClient(
            configuration: config,
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "access-token" }
        )

        try await client.uploadToSTS(
            url: URL(string: "https://oss.example.com/mistakes/u1/put.jpg")!,
            data: Data([0x89]), contentType: "image/jpeg"
        )

        #expect(observed.get()! == "Bearer access-token", "白名单对象存储域正常附 Bearer")
    }

    @Test("confirmOCR：请求体 content/kp_ids/accepted + Mistake 响应解码")
    func confirmOCRRoundTrip() async throws {
        let mistakeID = UUID()
        let path = "/mistakes/\(mistakeID.uuidString.lowercased())/confirm-ocr"
        let observed = TokenRefreshTests.LockedBox<(auth: String?, body: Data?)?>(nil)
        StubURLProtocol.setHandler(forPath: path) { request in
            observed.withLock {
                $0 = (request.value(forHTTPHeaderField: "Authorization"),
                      StubURLProtocolSupport.bodyData(request))
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: """
            {
              "id": "\(mistakeID.uuidString.lowercased())",
              "subject_id": 1,
              "content": {"stem_text": "已知 x+y=5，求 xy 最大值", "images": ["user-1/2026-10/abc.jpg"]},
              "mastery": "UNMASTERED",
              "ocr_status": "DONE",
              "source": "capture",
              "kp_ids": [11, 12],
              "created_at": "2026-10-10T11:00:00Z",
              "updated_at": "2026-10-10T11:05:00Z"
            }
            """)
        }
        let (client, _) = makeClient()
        let content = MistakeContent(stemText: "已知 x+y=5，求 xy 最大值",
                                     images: ["user-1/2026-10/abc.jpg"])

        let mistake = try await client.confirmOCR(id: mistakeID, content: content,
                                                  kpIDs: [11, 12], accepted: true)

        #expect(mistake.id == mistakeID)
        #expect(mistake.ocrStatus == .done)
        #expect(mistake.content.stemText == "已知 x+y=5，求 xy 最大值")
        #expect(mistake.kpIDs == [11, 12])

        let seen = observed.get()
        #expect(seen?.auth == "Bearer access-token")
        let body = try #require(seen?.body)
        let value = try JSONDecoder().decode(JSONValue.self, from: body)
        #expect(value["accepted"] == .bool(true))
        #expect(value["kp_ids"] == .array([.int(11), .int(12)]))
        #expect(value["content"]?["stem_text"] == .string("已知 x+y=5，求 xy 最大值"),
                "请求体 content 用 snake_case wire 键")
    }
}
