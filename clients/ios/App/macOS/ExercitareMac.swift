import AppKit
import SwiftUI

/// macOS 平台入口（双 target 之一：ExercitareMac）。
///
/// 主窗口是「Exercitare」界面（SharedApp/Exercitare/ 目录）：悬浮侧栏 + 学习首页/复习/错题/AI 导师/资料库等全部页面。
/// 默认连接本机后端（AppEnvironment.live：登录、错题、复习、标签、知识图谱、拍照录入都是真实数据，见 ExercitareLive.swift）；
/// 启动参数加 `-ExercitareDemo`（或测试环境变量 `EXERCITARE_DEMO=1`）则完全使用演示数据。AI 导师、资料库、学习计划、竞赛、班级与家庭、模型设置目前仍是演示数据。
///
/// 桌面独有交互（§4.4，实现见 MacDesktopInteraction.swift）：
/// - 菜单命令与快捷键：⌘1…9 切页、⌘N 快速录入、⌘K 搜索、⌘R 立即同步、⌘0 打开主窗口
/// - 多窗口：错题详情独立窗口（WindowGroup(id:for:) 承载 mistake id）
/// - 菜单栏常驻：MenuBarExtra（待复习数 + 快速操作 + 退出）
/// - 全局快捷键：⌥⌘N 快速录入（全局监听需辅助功能权限，未授权退化为前台生效）
/// - 关闭最后一个窗口不退出（MacAppDelegate），App 驻留菜单栏
@main
struct ExercitareMac: App {
    private static var isDemo: Bool {
        ProcessInfo.processInfo.arguments.contains("-ExercitareDemo") || ProcessInfo.processInfo.environment["EXERCITARE_DEMO"] == "1"
    }

    @StateObject private var store = ExercitareStore(env: isDemo ? nil : AppEnvironment.live(), libraryStorageURL: ExercitareLibraryPersistence.defaultURL)
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    /// 全局快捷键监听器（首次主窗口出现时启动，App 生命周期内常驻）
    @State private var hotKeyMonitor: GlobalHotKeyMonitor?

    var body: some Scene {
        WindowGroup(id: "main") {
            ExercitareRootView()
                .environmentObject(store)
                .onAppear { startGlobalHotKey() }
                .task { await store.bootstrapLive() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            MacMenuCommands(store: store)
        }

        // 错题详情独立窗口：按 mistake id 开窗
        WindowGroup("错题详情", id: "mistake-detail", for: String.self) { $mistakeID in
            if let mistakeID {
                ExercitareMistakeWindow(mistakeID: mistakeID)
                    .environmentObject(store)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 680)

        // 菜单栏常驻（macOS 13+）：待复习数 + 快速操作 + 退出
        MenuBarExtra("Exercitare", systemImage: "book.closed") {
            MacMenuBarContent(store: store)
        }
    }

    /// 启动全局快捷键（⌥⌘N 快速录入；幂等，主窗口每次出现只启动一次）
    private func startGlobalHotKey() {
        guard hotKeyMonitor == nil else { return }
        let monitor = GlobalHotKeyMonitor { [store, openWindow] in
            activateMainWindow(store: store, openWindow: openWindow, page: .capture)
        }
        monitor.start()
        hotKeyMonitor = monitor
    }
}
