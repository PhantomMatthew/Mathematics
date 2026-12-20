import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 同步调度器（SYNC_PROTOCOL.md §9.1 触发时机的实现）。
///
/// 触发源：
/// - `start()`：App 启动立即同步一次，并挂前台通知监听
///   （iOS `UIApplication.willEnterForegroundNotification` /
///    macOS `NSApplication.didBecomeActiveNotification`）
/// - `notifyChanged()`：本地数据变更后 30s 防抖触发（高频编辑合并成一次 syncAll）
/// - iOS 后台刷新（BGTaskScheduler）由 App 层注册后直接调 `syncNow()`
///
/// 执行语义：同一时间只跑一轮 syncAll；运行期间到达的触发合并为
/// 「结束后再补一轮」，不并发叠加。
public actor SyncScheduler {

    /// 一轮全量同步（生产实现 SyncEngine.syncAll）
    public typealias SyncAction = @Sendable () async -> Void

    private let sync: SyncAction
    private let debounce: TimeInterval
    private let sleep: @Sendable (TimeInterval) async -> Void

    private var debounceTask: Task<Void, Never>?
    /// 进行中（或刚排队）的一轮同步；nil 表示空闲
    private var currentRun: Task<Void, Never>?
    /// 运行期间有新触发 → 结束后补一轮
    private var rerunRequested = false
    private var started = false
    private var suspended = false
    /// 前台通知 observer token（持有以便 stop 时移除，防泄漏/重复触发）
    private var foregroundObserver: NSObjectProtocol?

    public init(
        sync: @escaping SyncAction,
        debounce: TimeInterval = 30,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = RetryPolicy.defaultSleep
    ) {
        self.sync = sync
        self.debounce = debounce
        self.sleep = sleep
    }

    // MARK: - 触发源

    /// 启动：立即一轮 + 注册前台通知（幂等，重复调用安全）
    public func start() {
        suspended = false
        guard !started else { return }
        started = true
        observeForegroundNotifications()
        triggerNow()
    }

    /// 停止：移除前台通知 observer（防泄漏/重复触发）+ 取消防抖排队。
    /// 进行中轮次不打断（其收尾自清 currentRun）。
    public func stop() {
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
            foregroundObserver = nil
        }
        debounceTask?.cancel()
        debounceTask = nil
        started = false
    }

    /// 登出时调用：禁止新触发、取消当前轮并等待收尾。须在当前同步任务之外调用。
    public func stopAndWait() async {
        stop()
        suspended = true
        currentRun?.cancel()
        await currentRun?.value
    }

    /// 立即触发（前台切回 / 推送到达 / 手动下拉刷新）
    public func triggerNow() {
        guard !suspended else { return }
        debounceTask?.cancel()
        debounceTask = nil
        requestRun()
    }

    /// 数据变更：30s 防抖（连续变更只触发一轮）
    public func notifyChanged() {
        guard !suspended else { return }
        debounceTask?.cancel()
        debounceTask = Task { [debounce, sleep] in
            await sleep(debounce)
            guard !Task.isCancelled else { return }
            self.requestRun()
        }
    }

    /// 触发一轮并等待结束（手动刷新 / BGTaskScheduler 收尾用）。
    /// 已有一轮在跑时不叠加新轮，直接等它收尾（该轮已覆盖此前全部变更）。
    public func syncNow() async {
        guard !suspended else { return }
        if currentRun == nil {
            currentRun = Task { await self.runLoop() }
        }
        if let run = currentRun {
            await run.value
        }
    }

    // MARK: - 内部

    private func requestRun() {
        guard !suspended else { return }
        if currentRun != nil {
            rerunRequested = true
            return
        }
        currentRun = Task { await self.runLoop() }
    }

    private func runLoop() async {
        // 触发（含 runLoop 启动前已排队的）置 rerunRequested；
        // 每轮结束后检查一次，需要则补轮。检查与清 currentRun 之间
        // 无 await，requestRun 不会在此间隙丢失补轮。
        while !Task.isCancelled {
            await sync()
            if !rerunRequested { break }
            rerunRequested = false
        }
        currentRun = nil
    }

    private func observeForegroundNotifications() {
        guard foregroundObserver == nil else { return }
        #if canImport(UIKit)
        let name = UIApplication.willEnterForegroundNotification
        #elseif canImport(AppKit)
        let name = NSApplication.didBecomeActiveNotification
        #else
        return
        #endif
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: name, object: nil, queue: nil
        ) { _ in
            Task { await self.triggerNow() }
        }
    }
}
