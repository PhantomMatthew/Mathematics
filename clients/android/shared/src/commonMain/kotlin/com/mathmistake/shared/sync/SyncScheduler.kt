package com.mathmistake.shared.sync

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * 同步调度骨架（协议 §9.1 触发时机）：
 * - onAppStart / onForeground：立即触发一轮 syncAll
 * - onLocalChange：数据变更后 30s 防抖合并触发
 * - 进行中重叠触发自动跳过（单并发）
 *
 * 平台落地：androidApp 由 WorkManager 周期任务兜底（有网约束 + 指数退避），
 * desktopApp 由协程定时器驱动（桌面无系统级后台任务，ARCHITECTURE.md §7）。
 */
class SyncScheduler(
    private val sync: suspend () -> Unit,
    private val scope: CoroutineScope,
    private val debounceMs: Long = 30_000, // §9.1：变更后 30s 防抖
    private val onError: (Throwable) -> Unit = {},
) {
    constructor(
        engine: SyncEngine,
        scope: CoroutineScope,
        debounceMs: Long = 30_000,
        onError: (Throwable) -> Unit = {},
    ) : this(engine::syncAll, scope, debounceMs, onError)

    private val stateLock = Any()
    private var debounceJob: Job? = null
    private var syncJob: Job? = null
    private var accepting = true

    /** 登录或恢复会话后启动同步，同时解除登出时的暂停状态。 */
    fun onAppStart() {
        synchronized(stateLock) { accepting = true }
        syncNow()
    }

    /** 前台切回（§9.1）。 */
    fun onForeground() = syncNow()

    /** 立即触发一轮同步；进行中的同步不重入。 */
    fun syncNow() {
        synchronized(stateLock) {
            if (!accepting || syncJob?.isActive == true) return
            val job = scope.launch(start = CoroutineStart.LAZY) { runSync() }
            syncJob = job
            job.start()
        }
    }

    /** 本地数据变更：30s 防抖（连续变更只触发一轮）。 */
    fun onLocalChange() {
        synchronized(stateLock) {
            if (!accepting) return
            debounceJob?.cancel()
            debounceJob = scope.launch {
                delay(debounceMs)
                syncNow()
            }
        }
    }

    /** 登出时禁止新同步并等待旧任务收尾；调用方须在当前同步任务之外。 */
    suspend fun stopAndJoin() {
        val active = synchronized(stateLock) {
            accepting = false
            debounceJob?.cancel()
            debounceJob = null
            syncJob
        }
        active?.cancel()
        active?.join()
    }

    private suspend fun runSync() {
        try {
            sync()
        } catch (t: Throwable) {
            if (t is CancellationException) throw t
            onError(t)
        } finally {
            val currentJob = currentCoroutineContext()[Job]
            synchronized(stateLock) {
                if (syncJob === currentJob) syncJob = null
            }
        }
    }
}
