import AppKit
import SwiftUI

/// macOS 桌面独有交互（ARCHITECTURE.md §4.4）：
/// 菜单命令与快捷键 / 错题详情独立窗口（场景接线见 MistakeAppMac）/
/// 菜单栏常驻 / 全局快捷键 / 关闭窗口不退出。

// MARK: - 窗口关闭行为

/// 关闭最后一个窗口不退出 App——菜单栏常驻生效的前提。
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

// MARK: - 共享动作

/// 唤起主窗口并激活 App（菜单命令 / 菜单栏 / 全局快捷键共用）
@MainActor
func activateMainWindow(env: AppEnvironment, openWindow: OpenWindowAction, tab: MainTab? = nil) {
    if let tab {
        env.selectedTab = tab
    }
    openWindow(id: "main")
    if #available(macOS 14.0, *) {
        NSApp.activate()
    } else {
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - 菜单命令与快捷键（SwiftUI Commands）

/// 应用内菜单：文件（快速录入/打开主窗口）+ 视图（七个 tab 切换）+ 操作（立即同步）。
struct MacMenuCommands: Commands {
    let env: AppEnvironment
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // 文件：替换默认的「新建窗口」项
        CommandGroup(replacing: .newItem) {
            Button("快速录入错题") {
                activateMainWindow(env: env, openWindow: openWindow, tab: .capture)
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("打开主窗口") {
                activateMainWindow(env: env, openWindow: openWindow)
            }
            .keyboardShortcut("0", modifiers: .command)
        }

        // 视图：八个 tab 切换（Cmd+1…8，与 RootView 的 TabView 顺序一致）
        CommandGroup(after: .sidebar) {
            Divider()
            tabButton("今日复习", tab: .review, key: "1")
            tabButton("错题", tab: .mistakes, key: "2")
            tabButton("录入", tab: .capture, key: "3")
            tabButton("练习", tab: .practice, key: "4")
            tabButton("竞赛", tab: .competition, key: "5")
            tabButton("知识", tab: .knowledge, key: "6")
            tabButton("统计", tab: .stats, key: "7")
            tabButton("导出", tab: .export, key: "8")
        }

        // 操作：数据动作
        CommandMenu("操作") {
            Button("立即同步") {
                Task { await env.sync.syncNow() }
            }
            .keyboardShortcut("r", modifiers: .command)
        }
    }

    private func tabButton(_ title: String, tab: MainTab, key: KeyEquivalent) -> some View {
        Button(title) {
            activateMainWindow(env: env, openWindow: openWindow, tab: tab)
        }
        .keyboardShortcut(key, modifiers: .command)
    }
}

// MARK: - 菜单栏常驻

/// 菜单栏图标内容：今日待复习数 + 快速操作（打开主窗口/快速录入/立即同步/退出）。
struct MacMenuBarContent: View {
    let env: AppEnvironment
    @Environment(\.openWindow) private var openWindow
    /// 今日待复习数（本地库直读，断网可用；加载失败则不显示该行）
    @State private var dueCount: Int?
    @State private var isSyncing = false

    var body: some View {
        if let dueCount {
            Text("今日待复习：\(dueCount) 题")
        }

        Divider()

        Button("打开主窗口") {
            activateMainWindow(env: env, openWindow: openWindow)
        }
        Button("快速录入") {
            activateMainWindow(env: env, openWindow: openWindow, tab: .capture)
        }
        Button(isSyncing ? "同步中…" : "立即同步") {
            sync()
        }
        .disabled(isSyncing)

        Divider()

        Button("退出错题本") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")

        // 菜单每次展开时刷新待复习数
        .task { await refreshDueCount() }
    }

    private func sync() {
        isSyncing = true
        Task {
            await env.sync.syncNow()
            isSyncing = false
            await refreshDueCount()
        }
    }

    /// 待复习数：本地库生成队列（离线优先，§9.3）；失败静默（菜单栏仅作提示）
    private func refreshDueCount() async {
        dueCount = (try? await env.review.todayQueue())?.count
    }
}

// MARK: - 全局快捷键

/// 系统级全局快捷键（⌥⌘N 快速录入）：NSEvent.addGlobalMonitorForEvents 实现。
///
/// 限制说明：
/// - 全局监听**只能响应、无法消费**事件（按键仍会到达前台 App）——系统 API 语义如此。
/// - 监听**其他 App** 前台时的键盘事件需要「辅助功能」权限
///   （系统设置 → 隐私与安全性 → 辅助功能）；未授权时仅在本 App 前台时收到事件，
///   退化为应用内快捷键（此时菜单 ⌘N 已覆盖，无功能缺失）。
/// - 沙盒启用后同样受上述权限约束（属可接受的降级）。
final class GlobalHotKeyMonitor: @unchecked Sendable {
    /// ⌥⌘N（option + command + N）
    static let keyEquivalent = "n"
    static let modifiers: NSEvent.ModifierFlags = [.option, .command]

    private var monitor: Any?
    private let action: @MainActor @Sendable () -> Void

    /// action 在主 actor 执行（切 tab / 开窗均为 UI 动作）
    init(action: @escaping @MainActor @Sendable () -> Void) {
        self.action = action
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [action] event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .contains(Self.modifiers),
                  event.charactersIgnoringModifiers?.lowercased() == Self.keyEquivalent
            else { return }
            Task { await action() }
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        stop()
    }
}
