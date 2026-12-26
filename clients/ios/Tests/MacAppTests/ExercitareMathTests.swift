import AppKit
import SwiftUI
import ExercitareClientCore
import XCTest
@testable import ExercitareMac

@MainActor
final class ExercitareMathTests: XCTestCase {
    func testOCRLatexIsPreferredForDisplay() {
        let remote = Mistake(
            subjectID: 1,
            content: MistakeContent(
                stemText: "计算 x^2 和 1/2",
                stemLatex: #"计算 $x^{2}$ 和 $\frac{1}{2}$"#
            )
        )
        let mistake = ExercitareMap.mistake(remote, plan: nil, due: false)
        XCTAssertEqual(mistake.stem, #"计算 $x^{2}$ 和 $\frac{1}{2}$"#)
    }

    func testTutorLatexFormatsAreNormalized() {
        let source = #"先看 **对称轴** \(x=-\frac{b}{2a}\)，再计算：$$f(x)=x^{2}-2x-3$$"#
        XCTAssertEqual(ExercitareLatex.normalize(source), #"先看 对称轴 $x=-\frac{b}{2a}$，再计算：$f(x)=x^{2}-2x-3$"#)
    }

    func testTutorPlainMathIsConverted() {
        let first = "把原式看成 k=1 到 39 的 {7k/40}，第 k 项与第 40−k 项配对；只有 7k/40 不是整数时才成立。"
        XCTAssertEqual(
            ExercitareLatex.normalizeTutor(first),
            #"把原式看成 $k=1$ 到 39 的 $\{\frac{7k}{40}\}$，第 $k$ 项与第 $40-k$ 项配对；只有 $\frac{7k}{40}$ 不是整数时才成立。"#
        )
        let second = "设 {7k/40}=r。因为 7k/40＋7(40−k)/40=7，第二个数可写成 7−7k/40。当 0<r<1 时继续。"
        XCTAssertEqual(
            ExercitareLatex.normalizeTutor(second),
            #"设 $\{\frac{7k}{40}\}=r$。因为 $\frac{7k}{40}$＋$\frac{7(40-k)}{40}=7$，第二个数可写成 $7-\frac{7k}{40}$。当 $0<r<1$ 时继续。"#
        )
    }

    func testSwiftMathProducesTypesetFormula() throws {
        let piece = try XCTUnwrap(ExercitareMathRenderer.piece(#"x^{2}+\frac{1}{2}+\sqrt{4}"#, size: 24, color: .black))
        XCTAssertGreaterThan(piece.size.width, 40)
        XCTAssertGreaterThan(piece.size.height, 20)
    }

    func testTutorComplexFormulaSupport() {
        let formulas = [
            #"\begin{aligned}x+1&=2\\x&=1\end{aligned}"#,
            #"\begin{cases}x+1,&x\geq0\\-x,&x<0\end{cases}"#,
            #"\boxed{x=1}"#,
            #"\overline{AB}"#,
            #"\left\lfloor\frac{3}{2}\right\rfloor"#,
            #"\sqrt[3]{x+1}"#,
        ]
        for latex in formulas {
            XCTAssertNotNil(ExercitareMathRenderer.piece(latex, size: 20, color: .black), latex)
        }
    }

    func testMathPreviewRendering() throws {
        let root = ExercitareMathText(#"先看 **对称轴** \(x=-\frac{b}{2a}\)，再计算 \[\frac{x+1}{\sqrt{4}}\]，最后化简 $$x^{2}-2x-3$$。"#, size: 22, color: .black)
            .padding(20).background(Color.white)
        try render(root, size: CGSize(width: 760, height: 150), name: "math-print.png")
    }

    func testTutorMultilineReplyRendering() throws {
        let reply = #"""
提示：设 \(B=\underbrace{1515\cdots15}_{1004\text{个 }15}\)，则
\[
B=15\sum_{k=0}^{1003}10^{2k},\qquad
\underbrace{333\cdots3}_{2008\text{个 }3}=\frac{10^{2008}-1}{3}.
\]
先观察减法的分段与借位规律。
"""#
        let lines = ExercitareLatex.normalize(reply).components(separatedBy: "\n")
        XCTAssertTrue(lines.contains { $0.contains("$B=15\\sum") })
        XCTAssertFalse(lines.contains { $0.contains("\\[") || $0.contains("\\]") })
        let root = VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                ExercitareMathText(line, size: 18, color: .black)
            }
        }
        .padding(20).background(Color.white)
        try render(root, size: CGSize(width: 900, height: 240), name: "tutor-math-print.png")
    }

    private func render<V: View>(_ root: V, size: CGSize, name: String) throws {
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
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
            let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}
