import AppKit
import SwiftUI
import XCTest
@testable import ExercitareMac

/// 渲染测试：把界面渲染成 PNG，用于目视检查版式。
/// 设置环境变量 TEST_RUNNER_EXERCITARE_SNAPSHOT_DIR=/某目录 后才会写文件；否则只验证能正常渲染。
@MainActor
final class ExercitareSnapshotTests: XCTestCase {
    static let outputDirectory: URL? = ProcessInfo.processInfo.environment["EXERCITARE_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// 渲染并返回「几乎全白」以外像素的占比，用来发现整页空白
    @discardableResult
    func render(_ name: String, size: CGSize = CGSize(width: 1440, height: 900), configure: (ExercitareStore) -> Void = { _ in }) throws -> Double {
        let store = ExercitareStore()
        configure(store)
        let host = NSHostingView(rootView: ExercitareRootView().environmentObject(store))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.setContentSize(size)
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        if let dir = Self.outputDirectory {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
        }
        // 抽样统计：去掉背景色后，有内容的像素占比
        var inked = 0, total = 0
        for y in stride(from: 40, to: rep.pixelsHigh, by: 6) {
            for x in stride(from: 300, to: rep.pixelsWide - 300, by: 6) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                total += 1
                if c.redComponent < 0.55 || c.greenComponent < 0.55 { inked += 1 }
            }
        }
        return Double(inked) / Double(max(1, total))
    }

    func assertDrawn(_ name: String, size: CGSize = CGSize(width: 1440, height: 900), minInk: Double = 0.004, configure: (ExercitareStore) -> Void = { _ in }) throws {
        let ink = try render(name, size: size, configure: configure)
        XCTAssertGreaterThan(ink, minInk, "\(name) 看起来是空白页（有内容像素占比 \(ink)）")
    }

    func testPages() throws {
        for p in ExercitarePage.allCases {
            try assertDrawn("page-\(p.rawValue)") { $0.go(p) }
        }
    }

    func testLogin() throws { try assertDrawn("login") { $0.loggedIn = false } }

    func testEmptyLiveLearningData() throws {
        try assertDrawn("empty-home") { s in
            s.clearDemoLearningData()
            s.loggedIn = true
        }
        try assertDrawn("empty-review") { s in
            s.clearDemoLearningData()
            s.loggedIn = true
            s.go(.review)
        }
    }

    func testStates() throws {
        try assertDrawn("review-answer") { s in s.go(.review); s.showAnswer() }
        try assertDrawn("review-done") { s in s.go(.review); s.review.index = s.review.queue.count }
        try assertDrawn("mistakes-ai") { s in
            s.go(.mistakes); s.selectedMistake = "m2"; s.shownAnswers = ["m2"]; s.hintCounts = ["m2": 1]; s.diagShown = ["m2"]
            let sid = s.contextSession(ExercitareLink(kind: .mistake, id: "m2"))
            if let i = s.sessions.firstIndex(where: { $0.id == sid }) {
                s.sessions[i].messages = [ExercitareMessage(role: .user, text: "给我一个提示"),
                    ExercitareMessage(role: .assistant, text: "先不看答案，我们一步一步来。\n先把 $f(x)$ 配方，看看对称轴在不在区间 $[0,3]$ 里。", cites: [ExercitareLink(kind: .mistake, id: "m2")])]
            }
        }
        try assertDrawn("mistakes-papers") { s in s.go(.mistakes); s.mistakesTab = .papers }
        try assertDrawn("capture-photo") { s in s.go(.capture); s.startCapture(.photo); s.cap.progress = 100 }
        try assertDrawn("capture-page") { s in s.go(.capture); s.startCapture(.page); s.cap.progress = 100 }
        try assertDrawn("capture-manual") { s in s.go(.capture); s.startCapture(.manual) }
        try assertDrawn("tutor-assess") { s in
            s.go(.tutor); s.tutorMode = .assess; s.startAssess("m2"); s.assess.step = 3
            s.assess.result = [ExercitareAssessStep(points: nil, evidence: "", feedback: "解答里没有配方，也没有写出对称轴。"), ExercitareAssessStep(points: 2, evidence: "f(0)=3，f(3)=0", feedback: "两个端点值算对了。"), ExercitareAssessStep(points: nil, evidence: "", feedback: "没有计算 $f(2)$。"), ExercitareAssessStep(points: nil, evidence: "", feedback: "无")]
        }
        try assertDrawn("practice-run") { s in
            s.go(.practice); s.practice.mode = .running
            s.practice.items = [ExercitarePracticeItem(question: s.bank[0], order: [0, 1, 2, 3], pick: 1, submitted: true)]
        }
        try assertDrawn("graph-list") { s in s.go(.graph); s.graphList = true; s.selectedKP = "kp6" }
        try assertDrawn("library-note") { s in s.go(.library); s.libTab = .note }
        try assertDrawn("library-file") { s in s.go(.library); s.libTab = .file }
        try assertDrawn("library-find") { s in s.go(.library); s.libTab = .find; s.libQuery = "对称轴" }
        try assertDrawn("groups-family") { s in s.go(.groups); s.groupsTab = .family; s.family.code = "482915"; s.generateRecoveryCodes() }
        try assertDrawn("groups-teach") { s in s.go(.groups); s.groupsTab = .teach; s.teachStudent = 1 }
        try assertDrawn("focus-on") { s in s.startFocus() }
        try assertDrawn("sidebar-mini") { s in s.sidebarMini = true }
    }

    func testModals() throws {
        try assertDrawn("modal-palette", minInk: 0.002) { s in s.modal = .palette }
        try assertDrawn("modal-export", minInk: 0.002) { s in s.modal = .export }
        try assertDrawn("modal-books", minInk: 0.002) { s in s.modal = .books }
        try assertDrawn("modal-preview", minInk: 0.002) { s in s.modal = .preview(question: "括号里是减 2，为什么顶点却在右边？", session: "t1") }
    }

    func testWindowSizes() throws {
        for (w, h) in [(1100, 760), (980, 660)] {
            try assertDrawn("size-\(w)-home", size: CGSize(width: w, height: h)) { $0.go(.home) }
            try assertDrawn("size-\(w)-mistakes", size: CGSize(width: w, height: h)) { $0.go(.mistakes) }
        }
    }
}

/// 具体像素检查：确认关键图形真的画了出来（而不仅仅是页面非空）。
/// 截图经过色彩管理，颜色会略有偏移，所以按「色相 + 饱和度」归类，不比较精确 RGB。
@MainActor
final class ExercitarePixelTests: XCTestCase {
    enum Hue { case blue, pink, green, cyan, navy }

    func matches(_ c: NSColor, _ hue: Hue) -> Bool {
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.usingColorSpace(.sRGB)?.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        let deg = h * 360
        switch hue {
        case .blue: return sat > 0.6 && b > 0.8 && (205...235).contains(deg)
        case .pink: return sat > 0.45 && b > 0.85 && (330...350).contains(deg)
        case .green: return sat > 0.25 && b > 0.55 && (120...160).contains(deg)
        case .cyan: return sat > 0.35 && b > 0.8 && (185...215).contains(deg)
        case .navy: return sat > 0.5 && b < 0.45 && (215...240).contains(deg)
        }
    }

    func count(_ rep: NSBitmapImageRep, _ hue: Hue) -> Int {
        var n = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                if let c = rep.colorAt(x: x, y: y), matches(c, hue) { n += 1 }
            }
        }
        return n
    }

    func snapshot(_ configure: (ExercitareStore) -> Void, size: CGSize = CGSize(width: 1440, height: 900)) throws -> NSBitmapImageRep {
        let store = ExercitareStore()
        configure(store)
        let host = NSHostingView(rootView: ExercitareRootView().environmentObject(store))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        window.orderOut(nil)
        return rep
    }

    func testStatsDonutAndLineAreDrawn() throws {
        let rep = try snapshot { $0.go(.stats) }
        XCTAssertGreaterThan(count(rep, .blue), 250, "折线、图例和环形图里的蓝色应该出现")
        XCTAssertGreaterThan(count(rep, .pink), 80, "错因分布环形图里的粉色分段应该出现")
        XCTAssertGreaterThan(count(rep, .green), 40, "已掌握知识点的绿色进度条应该出现")
    }

    func testGraphNodesAreColoredByMastery() throws {
        let rep = try snapshot { $0.go(.graph) }
        XCTAssertGreaterThan(count(rep, .pink), 60, "未掌握的知识点应是粉色描边")
        XCTAssertGreaterThan(count(rep, .green), 20, "已掌握的知识点应是绿色描边")
    }

    func testHomeBarsAndFocusCardAreDrawn() throws {
        let rep = try snapshot { $0.go(.home) }
        XCTAssertGreaterThan(count(rep, .cyan), 100, "练习正确率的胶囊柱应该出现")
        XCTAssertGreaterThan(count(rep, .navy), 300, "专注卡片的深蓝底应该出现")
    }
}
