#if os(iOS)
import BackgroundTasks
import Foundation
import ExercitareClientCore

private struct ExercitareBackgroundRefreshBox: @unchecked Sendable {
    let task: BGAppRefreshTask
}

/// iOS 后台同步（SYNC_PROTOCOL.md §9.1：系统后台任务触发时机）。
enum BackgroundSync {
    /// 与 Info.plist BGTaskSchedulerPermittedIdentifiers 一致
    static let refreshTaskIdentifier = "com.phantommatthew.exercitare.sync"

    /// 启动时调用一次
    static func register(scheduler: SyncScheduler) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: LegacyAppIdentity.refreshTaskIdentifier)
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: refreshTaskIdentifier,
            using: .main
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else { return }
            handle(refreshTask: ExercitareBackgroundRefreshBox(task: refreshTask), scheduler: scheduler)
        }
        scheduleNext()
    }

    /// 预约下一次后台刷新（系统不保证准时；earliest 只是下限）
    static func scheduleNext(earliest: TimeInterval = 15 * 60) {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: earliest)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(refreshTask: ExercitareBackgroundRefreshBox, scheduler: SyncScheduler) {
        scheduleNext()
        let syncTask = Task { @MainActor in
            await scheduler.syncNow()
            // 已被 expirationHandler 取消时由它报 success:false，这里不重复收尾
            if !Task.isCancelled {
                refreshTask.task.setTaskCompleted(success: true)
            }
        }
        refreshTask.task.expirationHandler = {
            DispatchQueue.main.async {
                syncTask.cancel()
                // 系统收回执行时间：必须收尾标记失败，否则 App 会被认为挂起违规
                refreshTask.task.setTaskCompleted(success: false)
            }
        }
    }
}
#endif
