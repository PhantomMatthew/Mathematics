package com.mathmistake.shared.sync

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class SyncSchedulerTest {

    @Test
    fun localChangeDebouncesForThirtySeconds() = runTest {
        var calls = 0
        val scheduler = SyncScheduler(sync = { calls++ }, scope = this, debounceMs = 30_000)

        scheduler.onLocalChange()
        advanceTimeBy(15_000)
        runCurrent()
        scheduler.onLocalChange() // 重新计时
        advanceTimeBy(29_999)
        runCurrent()
        assertEquals(0, calls, "30s 防抖窗口内不应触发（§9.1）")

        advanceTimeBy(2)
        runCurrent()
        assertEquals(1, calls, "窗口内连续变更应合并为一轮")
    }

    @Test
    fun appStartAndForegroundTriggerImmediately() = runTest {
        var calls = 0
        val scheduler = SyncScheduler(sync = { calls++ }, scope = this)

        scheduler.onAppStart()
        runCurrent()
        assertEquals(1, calls)

        scheduler.onForeground()
        runCurrent()
        assertEquals(2, calls)
    }

    @Test
    fun overlappingTriggerIsSkippedWhileSyncRunning() = runTest {
        var calls = 0
        val gate = CompletableDeferred<Unit>()
        val scheduler = SyncScheduler(sync = { calls++; gate.await() }, scope = this)

        scheduler.syncNow()
        runCurrent()
        assertEquals(1, calls)

        scheduler.syncNow() // 进行中：应跳过
        runCurrent()
        gate.complete(Unit)
        advanceUntilIdle()
        assertEquals(1, calls, "同步进行中重叠触发应跳过（单并发）")
    }

    @Test
    fun syncErrorIsReportedAndSchedulerRecovers() = runTest {
        var fail = true
        var calls = 0
        val errors = mutableListOf<Throwable>()
        val scheduler = SyncScheduler(
            sync = { if (fail) throw RuntimeException("boom") else calls++ },
            scope = this,
            onError = { errors += it },
        )

        scheduler.syncNow()
        advanceUntilIdle()
        assertEquals(1, errors.size)
        assertTrue(errors[0].message == "boom")

        fail = false
        scheduler.syncNow()
        advanceUntilIdle()
        assertEquals(1, calls, "失败后下一轮同步应正常恢复")
    }

    @Test
    fun stopAndJoinCancelsOldSyncAndAppStartResumes() = runTest {
        var calls = 0
        val started = CompletableDeferred<Unit>()
        val gate = CompletableDeferred<Unit>()
        val scheduler = SyncScheduler(
            sync = {
                calls++
                if (calls == 1) {
                    started.complete(Unit)
                    gate.await()
                }
            },
            scope = this,
        )
        scheduler.syncNow()
        started.await()

        val stopping = launch { scheduler.stopAndJoin() }
        runCurrent()
        assertTrue(stopping.isCompleted)
        scheduler.syncNow()
        scheduler.onLocalChange()
        advanceUntilIdle()
        assertEquals(1, calls, "登出暂停期间不得再次启动同步")

        scheduler.onAppStart()
        advanceUntilIdle()
        assertEquals(2, calls, "重新登录后必须恢复同步")
    }
}
