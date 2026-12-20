import Foundation
import Testing
@testable import ExercitareClientCore

/// APIClient 重试退避层用例（SYNC_PROTOCOL.md §12）：
/// 429 读 Retry-After、5xx 指数退避（上限 3 次）、网络错误立即重试 1 次、410 不重试。
/// 时钟注入 SleepRecorder，退避序列可断言且零真实等待。
struct RetryPolicyTests {

    private func makeClient(sleeper: SleepRecorder) -> APIClient {
        APIClient(
            configuration: .init(baseURL: URL(string: "https://stub.local")!, deviceID: UUID()),
            session: StubURLProtocolSupport.makeSession(),
            tokenProvider: { "test-token" },
            retryPolicy: RetryPolicy(
                sleep: { seconds in sleeper.sleep(seconds) },
                jitterFactor: { 1.0 }  // 关闭抖动便于断言
            )
        )
    }

    private func get(_ client: APIClient, path: String) async throws {
        _ = try await client.request(
            path: path, method: "GET",
            body: nil as APIClient.Empty?, authorized: true
        ) as APIClient.Empty
    }

    @Test("429：按 Retry-After 退避后重试成功（§12 RATE_LIMITED）")
    func rateLimitedHonorsRetryAfter() async throws {
        let sleeper = SleepRecorder()
        let lock = NSLock()
        var calls = 0
        StubURLProtocol.setHandler(forPath: "/t/429") { request in
            lock.lock()
            calls += 1
            let n = calls
            lock.unlock()
            if n == 1 {
                return StubURLProtocolSupport.jsonResponse(
                    request, status: 429, json: #"{"code":"RATE_LIMITED"}"#,
                    headers: ["Retry-After": "7"]
                )
            }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: "{}")
        }

        try await get(makeClient(sleeper: sleeper), path: "/t/429")

        #expect(calls == 2)
        #expect(sleeper.recorded == [7.0], "退避时间取自 Retry-After 头")
    }

    @Test("5xx：指数退避 1s→2s→4s，上限 3 次后放弃（§12）")
    func serverErrorExponentialBackoffCappedAt3() async throws {
        let sleeper = SleepRecorder()
        let lock = NSLock()
        var calls = 0
        StubURLProtocol.setHandler(forPath: "/t/500") { request in
            lock.lock()
            calls += 1
            lock.unlock()
            return StubURLProtocolSupport.jsonResponse(request, status: 500, json: "{}")
        }

        await #expect(throws: APIClient.APIError.serverError(status: 500)) {
            try await get(makeClient(sleeper: sleeper), path: "/t/500")
        }
        #expect(calls == 4, "首次 + 3 次重试")
        #expect(sleeper.recorded == [1.0, 2.0, 4.0], "指数退避序列（抖动已关闭）")
    }

    @Test("网络错误：立即重试 1 次，不退避")
    func transportErrorRetriesOnceImmediately() async throws {
        let sleeper = SleepRecorder()
        let lock = NSLock()
        var calls = 0
        StubURLProtocol.setHandler(forPath: "/t/net") { request in
            lock.lock()
            calls += 1
            let n = calls
            lock.unlock()
            if n == 1 { throw URLError(.notConnectedToInternet) }
            return StubURLProtocolSupport.jsonResponse(request, status: 200, json: "{}")
        }

        try await get(makeClient(sleeper: sleeper), path: "/t/net")

        #expect(calls == 2)
        #expect(sleeper.recorded.isEmpty, "网络错误重试不 sleep")
    }

    @Test("网络错误重试 1 次后仍失败 → 抛 transport")
    func transportErrorGivesUpAfterOneRetry() async throws {
        let sleeper = SleepRecorder()
        let lock = NSLock()
        var calls = 0
        StubURLProtocol.setHandler(forPath: "/t/net2") { _ in
            lock.lock()
            calls += 1
            lock.unlock()
            throw URLError(.notConnectedToInternet)
        }

        await #expect(throws: APIClient.APIError.self) {
            try await get(makeClient(sleeper: sleeper), path: "/t/net2")
        }
        #expect(calls == 2, "首次 + 1 次重试")
    }

    @Test("410 CURSOR_EXPIRED：不重试，直接抛给 SyncEngine 走全量重建（§8.2）")
    func cursorExpiredNeverRetried() async throws {
        let sleeper = SleepRecorder()
        let lock = NSLock()
        var calls = 0
        StubURLProtocol.setHandler(forPath: "/t/410") { request in
            lock.lock()
            calls += 1
            lock.unlock()
            return StubURLProtocolSupport.jsonResponse(
                request, status: 410, json: #"{"code":"CURSOR_EXPIRED","min_available_seq":88420}"#
            )
        }

        await #expect(throws: APIClient.APIError.cursorExpired(minAvailableSeq: 88420)) {
            try await get(makeClient(sleeper: sleeper), path: "/t/410")
        }
        #expect(calls == 1)
        #expect(sleeper.recorded.isEmpty)
    }

    @Test("未单列 4xx（403/422）：归 badRequest 不可重试，不进 serverError 退避（§12）")
    func unlisted4xxNeverRetriedAsServerError() async throws {
        for status in [403, 405, 422] {
            let sleeper = SleepRecorder()
            let lock = NSLock()
            var calls = 0
            let path = "/t/\(status)"
            StubURLProtocol.setHandler(forPath: path) { request in
                lock.lock()
                calls += 1
                lock.unlock()
                return StubURLProtocolSupport.jsonResponse(
                    request, status: status, json: #"{"code":"FORBIDDEN_OR_INVALID"}"#
                )
            }

            await #expect(throws: APIClient.APIError.badRequest(
                code: "FORBIDDEN_OR_INVALID", message: "HTTP \(status)"
            )) {
                try await get(makeClient(sleeper: sleeper), path: path)
            }
            #expect(calls == 1, "HTTP \(status) 不应触发任何重试")
            #expect(sleeper.recorded.isEmpty, "HTTP \(status) 不应发生退避 sleep")
        }
    }

    @Test("取消语义：URLError.cancelled 直接抛 CancellationError，不进 transport 重试")
    func cancelledRequestRethrowsWithoutRetry() async throws {
        let sleeper = SleepRecorder()
        let lock = NSLock()
        var calls = 0
        StubURLProtocol.setHandler(forPath: "/t/cancelled") { _ in
            lock.lock()
            calls += 1
            lock.unlock()
            throw URLError(.cancelled)
        }

        await #expect(throws: CancellationError.self) {
            try await get(makeClient(sleeper: sleeper), path: "/t/cancelled")
        }
        #expect(calls == 1, "取消不得被当作网络错误重试")
        #expect(sleeper.recorded.isEmpty)
    }

    @Test("transport 错误保留 URLError.code（不只 localizedDescription）")
    func transportErrorKeepsURLErrorCode() async throws {
        StubURLProtocol.setHandler(forPath: "/t/timeout") { _ in
            throw URLError(.timedOut)
        }
        do {
            try await get(makeClient(sleeper: SleepRecorder()), path: "/t/timeout")
            Issue.record("应当抛出 transport")
        } catch APIClient.APIError.transport(let message) {
            #expect(message.contains("URLError(\(URLError.timedOut.rawValue))"), "应含错误码：\(message)")
        }
    }
}
