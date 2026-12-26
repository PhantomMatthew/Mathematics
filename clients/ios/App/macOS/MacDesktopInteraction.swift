import AppKit
import SwiftUI

/// macOS 桌面独有交互（ARCHITECTURE.md §4.4）：
/// 菜单命令与快捷键 / 错题详情独立窗口（场景接线见 ExercitareMac）/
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
func activateMainWindow(store: ExercitareStore, openWindow: OpenWindowAction, page: ExercitarePage? = nil) {
    if let page {
        store.go(page)
    }
    openWindow(id: "main")
    if #available(macOS 14.0, *) {
        NSApp.activate()
    } else {
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - 菜单命令与快捷键（SwiftUI Commands）

/// 应用内菜单：文件（快速录入/搜索/打开主窗口）+ 视图（页面切换）+ 操作（立即同步/专注）。
struct MacMenuCommands: Commands {
    let store: ExercitareStore
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("快速录入错题") {
                activateMainWindow(store: store, openWindow: openWindow, page: .capture)
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("搜索…") {
                activateMainWindow(store: store, openWindow: openWindow)
                store.modal = .palette
            }
            .keyboardShortcut("k", modifiers: .command)

            Button("打开主窗口") {
                activateMainWindow(store: store, openWindow: openWindow)
            }
            .keyboardShortcut("0", modifiers: .command)
        }

        // 视图：前九个页面 ⌘1…⌘9，其余通过侧栏或搜索进入
        CommandGroup(after: .sidebar) {
            Divider()
            ForEach(Array(ExercitarePage.navigation.prefix(9).enumerated()), id: \.element) { i, page in
                Button(page.title) {
                    activateMainWindow(store: store, openWindow: openWindow, page: page)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Divider()
            Button("显示或隐藏侧栏") {
                store.sidebarMini = !(store.sidebarMini ?? false)
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
        }

        CommandMenu("操作") {
            Button("立即同步") { store.syncNow() }
                .keyboardShortcut("r", modifiers: .command)
            Button(store.focus.on ? "结束专注" : "开始专注") {
                if store.focus.on { store.finishFocus(completed: false) } else { store.startFocus() }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        }
    }
}

// MARK: - 菜单栏常驻

/// 菜单栏图标内容：今日待复习数 + 快速操作（打开主窗口/快速录入/立即同步/退出）。
struct MacMenuBarContent: View {
    @ObservedObject var store: ExercitareStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("今日待复习：\(store.dueCount) 题")

        Divider()

        Button("打开主窗口") {
            activateMainWindow(store: store, openWindow: openWindow)
        }
        Button("快速录入") {
            activateMainWindow(store: store, openWindow: openWindow, page: .capture)
        }
        Button(store.syncing ? "同步中…" : "立即同步") {
            store.syncNow()
        }
        .disabled(store.syncing)

        Divider()

        Button("退出 Exercitare") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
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

    /// action 在主 actor 执行（切页 / 开窗均为 UI 动作）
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
