import AppKit
import ExercitareClientCore
import SwiftUI
import XCTest
@testable import ExercitareMac

@MainActor
final class ExercitareRetestPaperTests: XCTestCase {
    private func makeStore() -> (ExercitareStore, MockServices.Export) {
        let export = MockServices.Export()
        let env = AppEnvironment(
            auth: MockServices.Auth(), review: MockServices.Review(), mistakes: MockServices.Mistakes(),
            tags: MockServices.Tags(), knowledge: MockServices.Knowledge(), deadLetters: MockServices.DeadLetters(),
            capture: MockServices.Capture(), practice: MockServices.Practice(), stats: MockServices.Stats(),
            export: export, pushTokens: MockServices.PushTokens(), profile: MockServices.Profile(),
            sync: MockServices.Sync(), onDeviceOCR: MockServices.OnDeviceOCR()
        )
        return (ExercitareStore(env: env), export)
    }

    func testCreateRetestPaperUsesBlankPaperOptionsAndKpFilter() async throws {
        let (s, export) = makeStore()
        s.retestScope = .kp
        s.retestKP = "kp3"
        s.retestShuffle = false
        s.retestCount = 2
        s.createRetestPaper()
        for _ in 0..<100 where s.retestBusy {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertFalse(s.retestBusy)
        XCTAssertNil(s.retestError)
        XCTAssertEqual(s.retestJob?.status, .done)
        let jobs = try await export.list(cursor: nil)
        XCTAssertEqual(jobs.items.first?.type, .retestPaper)
        XCTAssertEqual(export.lastFilters?.kpIDs, [3])
        XCTAssertEqual(export.lastIncludeAnswers, false)
        XCTAssertEqual(export.lastShuffle, false)
        XCTAssertEqual(export.lastQuestionLimit, 2)

        s.openRetestPreview()
        XCTAssertEqual(s.retestPreview?.id, s.retestJob?.id)
    }

    func testRetestSelectionHonorsCustomCount() {
        let (s, _) = makeStore()
        s.retestScope = .all
        s.retestShuffle = false
        s.retestCount = 3
        XCTAssertEqual(s.retestSelection.map(\.id), Array(s.mistakes.prefix(3)).map(\.id))
        s.retestCount = 500
        XCTAssertEqual(s.retestSelection.count, s.mistakes.count)
    }

    func testCustomCountControlRendering() throws {
        let (s, _) = makeStore()
        s.retestCount = 12
        let host = NSHostingView(rootView: ExercitareRetestPaperSheet().environmentObject(s))
        host.frame = NSRect(x: 0, y: 0, width: 680, height: 540)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        XCTAssertGreaterThan(image.pixelsWide, 0)
        if let directory = ProcessInfo.processInfo.environment["EXERCITARE_SNAPSHOT_DIR"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("retest-custom-count.png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
        }
    }

    func testRetestScopeFilters() {
        let (s, _) = makeStore()
        s.retestScope = .all
        XCTAssertTrue(s.retestFilters.isEmpty)
        s.retestScope = .unmastered
        XCTAssertEqual(s.retestFilters.mastery, [Mastery.unmastered.rawValue])
        s.retestScope = .kp
        s.retestKP = "kp12"
        XCTAssertEqual(s.retestFilters.kpIDs, [12])
    }
}
