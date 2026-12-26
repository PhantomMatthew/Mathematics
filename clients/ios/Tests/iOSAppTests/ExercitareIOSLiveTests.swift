import XCTest
import ExercitareClientCore
@testable import Exercitare

@MainActor
final class ExercitareIOSLiveTests: XCTestCase {
    func testLoginLoadsRealDataAndProtectedPhoto() async throws {
        guard let phone = ProcessInfo.processInfo.environment["EXERCITARE_LIVE_PHONE"],
              let code = ProcessInfo.processInfo.environment["EXERCITARE_LIVE_CODE"] else {
            throw XCTSkip("未设置 EXERCITARE_LIVE_PHONE / EXERCITARE_LIVE_CODE，跳过真实后端测试")
        }
        let env = AppEnvironment.live(tokenStore: InMemoryTokenStore(), localStore: try GRDBLocalStore.makeInMemory())
        let store = ExercitareStore(env: env)
        try await store.liveLogin(phone: phone, code: code)

        XCTAssertTrue(store.loggedIn)
        XCTAssertNil(store.liveError)
        XCTAssertGreaterThanOrEqual(store.mistakes.count, 75)
        XCTAssertGreaterThanOrEqual(store.dueCount, 50)
        XCTAssertFalse(store.kps.isEmpty)
        XCTAssertFalse(store.edges.isEmpty)
        XCTAssertTrue(store.tags.contains { $0.name == "行程与时钟" })

        let first = try XCTUnwrap(store.mistakes.first { $0.source.contains("第 1 题") })
        XCTAssertFalse(first.stem.contains("\\("))
        XCTAssertFalse(first.answer.isEmpty)
        let key = try XCTUnwrap(first.images.first)
        store.loadPhoto(key)
        for _ in 0..<50 where store.photos[key] == nil {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        let image = try XCTUnwrap(store.photos[key])
        XCTAssertGreaterThan(image.size.width, 500)
    }
}
