import AppKit
import SwiftUI
import XCTest
import MistakeClientCore
@testable import MistakeAppMac

/// 连本机真实后端的集成测试（需要 make devstack-up，并已用 scripts/import_samples.py 导入样例）。
/// 只有设置了 TEST_RUNNER_ZY_LIVE_PHONE=13800001212 才会运行；用内存令牌和内存库，不碰 Keychain 和本机数据库。
/// 设置 TEST_RUNNER_ZY_SNAPSHOT_DIR 可顺便截图。
@MainActor
final class ZYLiveTests: XCTestCase {
    private func loggedInStore() async throws -> ZYStore {
        guard let phone = ProcessInfo.processInfo.environment["ZY_LIVE_PHONE"] else { throw XCTSkip("未设置 ZY_LIVE_PHONE，跳过真实后端测试") }
        let env = AppEnvironment.live(tokenStore: InMemoryTokenStore(), localStore: try GRDBLocalStore.makeInMemory())
        let store = ZYStore(env: env)
        XCTAssertFalse(store.loggedIn, "连后端时应先停在登录页")
        try await store.liveSendCode(phone: phone)
        let code = await ZYStore.devSMSCode(phone: phone)
        try await store.liveLogin(phone: phone, code: try XCTUnwrap(code, "读不到开发验证码"))
        return store
    }

    private func snapshot(_ store: ZYStore, _ name: String, size: CGSize = CGSize(width: 1440, height: 900)) throws {
        guard let dir = ProcessInfo.processInfo.environment["ZY_SNAPSHOT_DIR"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) else { return }
        let host = NSHostingView(rootView: ZYRootView().environmentObject(store))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
    }

    /// 桌面端没有签名证书时（ad-hoc）Keychain 也要能存取令牌，否则登录后重启就丢会话
    func testKeychainRoundTripWhenAdHocSigned() throws {
        guard ProcessInfo.processInfo.environment["ZY_LIVE_PHONE"] != nil else { throw XCTSkip("未设置 ZY_LIVE_PHONE") }
        let store = KeychainTokenStore(service: "com.phantommatthew.mistake.test-\(UUID().uuidString)")
        let tokens = StoredTokens(accessToken: "a", accessTokenExpiresAt: Date().addingTimeInterval(60), refreshToken: "r", refreshTokenExpiresAt: Date().addingTimeInterval(600))
        try store.save(tokens)
        XCTAssertEqual(try store.load()?.refreshToken, "r")
        try store.clear()
        XCTAssertNil(try store.load())
    }

    func testLoginLoadsRealData() async throws {
        let s = try await loggedInStore()
        XCTAssertTrue(s.loggedIn)
        XCTAssertNil(s.liveError)
        XCTAssertGreaterThanOrEqual(s.mistakes.count, 75, "样例 75 题应全部同步下来")
        XCTAssertGreaterThanOrEqual(s.dueCount, 50, "75 题都已到期，今日复习队列至少放满 50 题（本地队列上限 50）")
        XCTAssertFalse(s.kps.isEmpty)
        XCTAssertFalse(s.edges.isEmpty, "知识点应带上级连线")
        XCTAssertTrue(s.tags.contains { $0.name == "行程与时钟" })

        let first = try XCTUnwrap(s.mistakes.first { $0.source.contains("第 1 题") })
        XCTAssertFalse(first.stem.contains("\\("), "后端的 \\( \\) 应转成 $ $ 才能排版")
        XCTAssertFalse(first.images.isEmpty, "样例题带原图")
        XCTAssertFalse(first.answer.isEmpty)

        let key = try XCTUnwrap(first.images.first)
        s.loadPhoto(key)
        for _ in 0..<50 where s.photos[key] == nil { try await Task.sleep(nanoseconds: 200_000_000) }
        let img = try XCTUnwrap(s.photos[key], "受保护的原图应能读出来")
        XCTAssertGreaterThan(img.size.width, 500)

        // 拍照录入：用样例照片走完 上传 → 识别 → 校对 → 保存，再删掉这道测试题
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("samples/20261212-math")
        let photo = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: sample, includingPropertiesForKeys: nil).first { $0.pathExtension.lowercased() == "jpg" })
        let before = s.mistakes.count
        s.liveCapture(photo: try Data(contentsOf: photo), name: "集成测试")
        for _ in 0..<150 where s.cap.progress < 100 { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(s.cap.progress, 100, "识别应在 30 秒内结束")
        XCTAssertNil(s.cap.failure)
        let remote = try XCTUnwrap(s.cap.remoteID)
        s.cap.form.stem = "集成测试题：$1+1=$ ？"
        s.cap.form.answer = "2"
        XCTAssertTrue(s.saveCapture())
        for _ in 0..<150 where s.cap.step != 3 { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(s.cap.step, 3, "保存后应进入完成页")
        for _ in 0..<50 where s.mistakes.count == before { try await Task.sleep(nanoseconds: 200_000_000) }
        XCTAssertEqual(s.mistakes.count, before + 1)
        XCTAssertEqual(s.mistake(remote)?.stem, "集成测试题：$1+1=$ ？")
        s.deleteMistake(remote)
        await s.env?.sync.syncNow()
        XCTAssertNil(s.mistake(remote))

        s.go(.mistakes); s.selectedMistake = first.id
        try snapshot(s, "live-mistakes")
        s.go(.review)
        try snapshot(s, "live-review")
        s.go(.graph)
        try snapshot(s, "live-graph")
        s.go(.home)
        try snapshot(s, "live-home")
    }
}
