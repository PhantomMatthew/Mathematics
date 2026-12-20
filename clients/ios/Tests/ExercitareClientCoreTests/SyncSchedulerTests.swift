import Foundation
#if canImport(AppKit)
import AppKit
#endif
import Testing
@testable import ExercitareClientCore

/// SyncScheduler 用例（§9.1 触发时机）：立即触发、30s 防抖合并、运行期触发补轮。
/// 用毫秒级真实延迟（debounce=0.05s）替代虚拟时钟——防抖语义本身就是时间窗。
struct SyncSchedulerTests {

    /// 记录调用次数并可控阻塞的 sync 动作
    final class SyncProbe: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var runCount = 0
        /// 每次 run 的执行耗时（模拟网络同步）
        var runDuration: TimeInterval = 0

        func run() async {
            let duration = beginRun()
            if duration > 0 {
                try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            }
        }

        /// 同步记账（NSLock 不跨 await）
        private func beginRun() -> TimeInterval {
            lock.lock()
            defer { lock.unlock() }
            runCount += 1
            return runDuration
        }

        func count() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return runCount
        }
    }

    @Test("triggerNow：立即执行一轮")
    func triggerNowRunsImmediately() async throws {
        let probe = SyncProbe()
        let scheduler = SyncScheduler(sync: { await probe.run() }, debounce: 60)
        await scheduler.triggerNow()
        await scheduler.syncNow()
        #expect(probe.count() == 1)
    }

    @Test("notifyChanged：30s 防抖——连续变更合并为一轮（§9.1）")
    func notifyChangedDebounces() async throws {
        let probe = SyncProbe()
        let scheduler = SyncScheduler(sync: { await probe.run() }, debounce: 0.1)
        await scheduler.notifyChanged()
        await scheduler.notifyChanged()
        await scheduler.notifyChanged()
        // 防抖窗口内不应触发
        #expect(probe.count() == 0)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(probe.count() == 1, "三次变更防抖合并为一轮")
    }

    @Test("运行期间的触发合并为补一轮，不并发叠加")
    func triggersDuringRunCoalesceToOneRerun() async throws {
        let probe = SyncProbe()
        probe.runDuration = 0.2
        let scheduler = SyncScheduler(sync: { await probe.run() }, debounce: 60)
        await scheduler.triggerNow()
        // 第一轮进行中连发三次触发 → 只补一轮
        await scheduler.triggerNow()
        await scheduler.triggerNow()
        await scheduler.triggerNow()
        await scheduler.syncNow()
        #expect(probe.count() == 2, "首轮 + 合并补轮")
    }

    @Test("syncNow 等待进行中的一轮结束")
    func syncNowWaitsForCompletion() async throws {
        let probe = SyncProbe()
        probe.runDuration = 0.15
        let scheduler = SyncScheduler(sync: { await probe.run() }, debounce: 60)
        await scheduler.triggerNow()
        await scheduler.syncNow()
        #expect(probe.count() == 1, "返回时同步已收尾")
    }

    @Test("stop：移除前台 observer + 取消未决防抖（防泄漏/重复触发）；幂等")
    func stopRemovesObserverAndCancelsDebounce() async throws {
        let probe = SyncProbe()
        let scheduler = SyncScheduler(sync: { await probe.run() }, debounce: 0.05)
        await scheduler.start()
        await scheduler.syncNow()
        let baseline = probe.count()

        await scheduler.notifyChanged()
        await scheduler.stop()
        await scheduler.stop()  // 幂等
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(probe.count() == baseline, "stop 后未决防抖不再触发")

        #if canImport(AppKit)
        // observer 已移除：通知不再触发同步
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(probe.count() == baseline, "前台通知 observer 已移除")
        #endif

        // stop 后可重新 start（状态复位）
        await scheduler.start()
        await scheduler.syncNow()
        #expect(probe.count() > baseline)
    }

    @Test("stopAndWait：取消并等待旧同步，禁止新触发，start 后恢复")
    func stopAndWaitCancelsAndResumes() async throws {
        let probe = SyncProbe()
        probe.runDuration = 10
        let scheduler = SyncScheduler(sync: { await probe.run() }, debounce: 60)
        await scheduler.triggerNow()
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(probe.count() == 1)

        await scheduler.stopAndWait()
        await scheduler.triggerNow()
        await scheduler.notifyChanged()
        await scheduler.syncNow()
        #expect(probe.count() == 1, "登出暂停期间不得再次启动同步")

        probe.runDuration = 0
        await scheduler.start()
        await scheduler.syncNow()
        #expect(probe.count() == 2, "重新登录后同步必须恢复")
    }
}
