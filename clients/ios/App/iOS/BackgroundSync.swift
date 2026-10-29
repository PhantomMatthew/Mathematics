#if os(iOS)
import BackgroundTasks
import Foundation
import MistakeClientCore

/// iOS 后台同步（SYNC_PROTOCOL.md §9.1：系统后台任务触发时机）。
///
/// ⚠️ Info.plist 必须声明后台任务标识符，否则 register 直接抛异常：
///   <key>BGTaskSchedulerPermittedIdentifiers</key>
///   <array><string>com.phantommatthew.mistake.sync</string></array>
/// 且 BGAppRefreshTask 要求 UIBackgroundModes 含 fetch。
/// （XcodeGen 工程已在 project.yml 的 MistakeApp.info.properties 里配置）
///
/// 注册时机：App 启动（MistakeApp.init）。系统按电量/网络择机调度，
/// 进入回调后跑一轮 syncAll 并预约下一次。
enum BackgroundSync {
    /// 与 Info.plist BGTaskSchedulerPermittedIdentifiers 一致
    static let refreshTaskIdentifier = "com.phantommatthew.mistake.sync"

    /// 启动时调用一次
    static func register(scheduler: SyncScheduler) {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: refreshTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else { return }
            handle(refreshTask: refreshTask, scheduler: scheduler)
        }
        scheduleNext()
    }

    /// 预约下一次后台刷新（系统不保证准时；earliest 只是下限）
    static func scheduleNext(earliest: TimeInterval = 15 * 60) {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: earliest)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(refreshTask: BGAppRefreshTask, scheduler: SyncScheduler) {
        scheduleNext()
        let syncTask = Task {
            await scheduler.syncNow()
            // 已被 expirationHandler 取消时由它报 success:false，这里不重复收尾
            if !Task.isCancelled {
                refreshTask.setTaskCompleted(success: true)
            }
        }
        refreshTask.expirationHandler = {
            syncTask.cancel()
            // 系统收回执行时间：必须收尾标记失败，否则 App 会被认为挂起违规
            refreshTask.setTaskCompleted(success: false)
        }
    }
}
#endif
