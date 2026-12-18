import SwiftUI
import UIKit
import XCTest
@testable import MistakeApp

@MainActor
final class ZYIOSTests: XCTestCase {
    func testEveryPageRendersCompactAndRegular() throws {
        for compact in [true, false] {
            let store = ZYStore()
            for page in ZYPage.allCases {
                store.go(page)
                let root = ZYPageBody()
                    .environmentObject(store)
                    .environment(\.zyCompact, compact)
                    .environment(\.zyContentWidth, compact ? 358 : 980)
                    .environment(\.zyWide, !compact)
                let controller = UIHostingController(rootView: root)
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: compact ? 390 : 1180, height: compact ? 844 : 820))
                window.rootViewController = controller
                window.makeKeyAndVisible()
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.03))
                XCTAssertFalse(controller.view.subviews.isEmpty, "\(page.rawValue) 在 compact=\(compact) 时应完成渲染")
                window.isHidden = true
            }
        }
    }

    func testMistakeOpensCompactDetailAndReturnsToList() {
        let store = ZYStore()
        let id = store.mistakes[0].id
        store.openMistake(id)
        XCTAssertEqual(store.page, .mistakes)
        XCTAssertEqual(store.selectedMistake, id)
        XCTAssertTrue(store.mistakeDetailPresented)
        store.mistakeDetailPresented = false
        XCTAssertFalse(store.mistakeDetailPresented)
    }

    func testReviewFlowUsesSharedStore() {
        let store = ZYStore()
        store.go(.review)
        guard let current = store.currentReview else {
            XCTFail("演示数据应包含今日复习")
            return
        }
        store.showAnswer()
        XCTAssertTrue(store.review.shown)
        store.grade(.good)
        XCTAssertEqual(store.review.index, 1)
        XCTAssertEqual(store.review.log.first?.id, current.id)
        XCTAssertEqual(store.review.log.first?.grade, .good)
        XCTAssertFalse(store.review.shown)
    }

    func testUIKitPhotoCompressionProducesReadableJPEG() throws {
        let size = CGSize(width: 80, height: 40)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let data = try XCTUnwrap(ZYStore.jpeg(image, maxEdge: 40))
        let compressed = try XCTUnwrap(UIImage(data: data))
        XCTAssertLessThanOrEqual(max(compressed.size.width * compressed.scale, compressed.size.height * compressed.scale), 40)
    }
}
