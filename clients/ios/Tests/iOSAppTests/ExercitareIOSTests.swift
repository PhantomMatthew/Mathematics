import SwiftUI
import UIKit
import XCTest
@testable import Exercitare

@MainActor
final class ExercitareIOSTests: XCTestCase {
    func testEveryPageRendersCompactAndRegular() throws {
        for compact in [true, false] {
            let store = ExercitareStore()
            for page in ExercitarePage.allCases {
                store.go(page)
                let root = ExercitarePageBody()
                    .environmentObject(store)
                    .environment(\.exercitareCompact, compact)
                    .environment(\.exercitareContentWidth, compact ? 358 : 980)
                    .environment(\.exercitareWide, !compact)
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
        let store = ExercitareStore()
        let id = store.mistakes[0].id
        store.openMistake(id)
        XCTAssertEqual(store.page, .mistakes)
        XCTAssertEqual(store.selectedMistake, id)
        XCTAssertTrue(store.mistakeDetailPresented)
        store.mistakeDetailPresented = false
        XCTAssertFalse(store.mistakeDetailPresented)
    }

    func testReviewFlowUsesSharedStore() {
        let store = ExercitareStore()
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

    func testTutorMathRendering() throws {
        let reply = #"""
把原式看成 k=1 到 39 的 {7k/40}，第 k 项与第 40−k 项配对。
先看 \(x=-\frac{b}{2a}\)，再化简：
\[
\begin{aligned}x+1&=2\\x&=1\end{aligned}
\]
\[
B=15\sum_{k=0}^{1003}10^{2k},\qquad
\underbrace{333\cdots3}_{2008\text{个 }3}=\frac{10^{2008}-1}{3}.
\]
最后比较 $\sqrt[3]{x+1}$ 与 $\boxed{x=1}$。
"""#
        let lines = ExercitareLatex.normalizeTutor(reply).components(separatedBy: "\n")
        let root = VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                ExercitareMathText(line, size: 18, color: .black)
            }
        }
        .padding(20).background(Color.white)
        let controller = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 420))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        controller.view.layoutIfNeeded()
        let renderer = UIGraphicsImageRenderer(bounds: controller.view.bounds)
        let image = renderer.image { _ in
            controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        XCTAssertGreaterThan(image.size.width, 0)
        if let directory = ProcessInfo.processInfo.environment["EXERCITARE_SNAPSHOT_DIR"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("ios-tutor-math.png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try XCTUnwrap(image.pngData()).write(to: url)
        }
    }

    func testUIKitPhotoCompressionProducesReadableJPEG() throws {
        let size = CGSize(width: 80, height: 40)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let data = try XCTUnwrap(ExercitareStore.jpeg(image, maxEdge: 40))
        let compressed = try XCTUnwrap(UIImage(data: data))
        XCTAssertLessThanOrEqual(max(compressed.size.width * compressed.scale, compressed.size.height * compressed.scale), 40)
    }
}
