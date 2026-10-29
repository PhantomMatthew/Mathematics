import AppKit
import SwiftUI

/// macOS 平台入口（双 target 之一：MistakeAppMac）。
/// 与 iOS 同一工程双 target，Domain/Data/Sync 100% 复用（ARCHITECTURE.md §4.0）。
///
/// 桌面端定位：管理 + 学习 + 导出场景（§4.0），无相机（录入降级为图片导入/截图粘贴）。
///
/// 桌面独有交互（§4.4，实现见 MacDesktopInteraction.swift）：
/// - 菜单命令与快捷键：Cmd+1…7 切 tab、Cmd+N 快速录入、Cmd+R 立即同步、Cmd+0 打开主窗口
/// - 多窗口：错题详情独立窗口（WindowGroup(id:for:) 承载 mistake id）
/// - 菜单栏常驻：MenuBarExtra（待复习数 + 快速操作 + 退出）
/// - 全局快捷键：⌥⌘N 快速录入（全局监听需辅助功能权限，未授权退化为前台生效）
/// - 关闭最后一个窗口不退出（MacAppDelegate），App 驻留菜单栏
///
/// 推送降级：异步任务完成靠「下次同步拉到 + 应用内轮询」（§4.4）。
/// 分发需配置开发者签名与公证，并选择 dmg + Sparkle 或 Mac App Store（§4.4）。
@main
struct MistakeAppMac: App {
    // 生产环境（macOS 无 BGTaskScheduler；SyncScheduler 的前台/防抖/定时触发已覆盖）
    @StateObject private var env = AppEnvironment.live()
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    /// 全局快捷键监听器（首次主窗口出现时启动，App 生命周期内常驻）
    @State private var hotKeyMonitor: GlobalHotKeyMonitor?

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environmentObject(env)
                .frame(minWidth: 720, minHeight: 480)
                .onAppear { startGlobalHotKey() }
        }
        .commands {
            MacMenuCommands(env: env)
        }
        // 桌面端窗口行为：关闭窗口不退出（MacAppDelegate 保证），菜单栏常驻接管
        .defaultSize(width: 960, height: 640)

        // 错题详情独立窗口：按 mistake id 开窗（详情视图复用 SharedApp 的 MistakeDetailView）
        WindowGroup("错题详情", id: "mistake-detail", for: UUID.self) { $mistakeID in
            if let mistakeID {
                MistakeDetailWindowView(mistakeID: mistakeID)
                    .environmentObject(env)
            }
        }
        .defaultSize(width: 640, height: 560)

        // 菜单栏常驻（macOS 13+）：待复习数 + 快速操作 + 退出
        MenuBarExtra("错题本", systemImage: "book.closed") {
            MacMenuBarContent(env: env)
        }
    }

    /// 启动全局快捷键（⌥⌘N 快速录入；幂等，主窗口每次出现只启动一次）
    private func startGlobalHotKey() {
        guard hotKeyMonitor == nil else { return }
        let monitor = GlobalHotKeyMonitor { [env, openWindow] in
            activateMainWindow(env: env, openWindow: openWindow, tab: .capture)
        }
        monitor.start()
        hotKeyMonitor = monitor
    }
}
