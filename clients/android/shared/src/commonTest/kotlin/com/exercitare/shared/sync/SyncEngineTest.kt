package com.exercitare.shared.sync

import com.exercitare.shared.model.MutationResult
import com.exercitare.shared.model.MutationStatus
import com.exercitare.shared.model.PullResponse
import com.exercitare.shared.model.PushResponse
import com.exercitare.shared.model.SyncOps
import com.exercitare.shared.model.SyncScopes
import com.exercitare.shared.net.CursorExpiredException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class SyncEngineTest {

    private val scope = SyncScopes.USER_DATA

    @Test
    fun inFlightConflictRetainsNewEdit() = runTest {
        val store = InMemoryLocalStore()
        assertInFlightConflictPreservesOverlay(store, { store.enqueueLocalChange(scope, it) }, false)
    }

    @Test
    fun inFlightConflictRetainsNewDelete() = runTest {
        val store = InMemoryLocalStore()
        assertInFlightConflictPreservesOverlay(store, { store.enqueueLocalChange(scope, it) }, true)
    }

    @Test
    fun inFlightPullRetainsLocalOverlays() = runTest {
        val store = InMemoryLocalStore()
        assertInFlightPullPreservesOverlays(store, { store.enqueueLocalChange(scope, it) }, false)
    }

    @Test
    fun inFlightExpiredPullRetainsLocalOverlays() = runTest {
        val store = InMemoryLocalStore()
        assertInFlightPullPreservesOverlays(store, { store.enqueueLocalChange(scope, it) }, true)
    }

    @Test
    fun olderAcknowledgmentsRetainPendingAndFailedAliases() = runTest {
        val store = InMemoryLocalStore()
        store.enqueueLocalChange(scope, pendingMutation("old", "same"))
        store.enqueueLocalChange(scope, pendingMutation("new", "same").copy(entityType = "mistakes"))
        store.applyChanges(scope, listOf(pullChange(30, "same")))
        store.markSynced(scope, "old", "same", 20)
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(scope, "same", "mistake")?.status)
        assertEquals(30, store.pendingMutations(scope, 20).single().baseSeq)
        store.enqueueLocalChange(scope, pendingMutation("ack", "same"))
        store.markFailed(scope, "new")
        store.markSynced(scope, "ack", "same", 21)
        assertEquals(LocalSyncStatus.FAILED, store.getEntity(scope, "same", "mistakes")?.status)
        assertEquals(30, store.getEntity(scope, "same", "mistake")?.syncSeq)
    }

    @Test
    fun pullAdvancesCursorThroughPages() = runTest {
        val api = FakeSyncApi()
        api.pullScript += { s, _ -> PullResponse(s, listOf(pullChange(1, "a"), pullChange(2, "b")), nextCursor = 2, hasMore = true) }
        api.pullScript += { s, _ -> PullResponse(s, listOf(pullChange(3, "c")), nextCursor = 3, hasMore = false) }
        val store = InMemoryLocalStore()

        SyncEngine(api, store).pullLoop(scope)

        assertEquals(3, store.getCursor(scope))
        assertEquals(listOf(scope to 0L, scope to 2L), api.pullCalls)
        assertEquals(setOf("a", "b", "c"), setOfNotNull(
            store.entity(scope, "a"), store.entity(scope, "b"), store.entity(scope, "c")).map { it.entityId }.toSet())
    }

    @Test
    fun pullAppliesDeleteAsTombstone() = runTest {
        val api = FakeSyncApi()
        api.pullScript += { s, _ -> PullResponse(s, listOf(pullChange(1, "a"), pullChange(2, "a", SyncOps.DELETE)), nextCursor = 2) }
        val store = InMemoryLocalStore()

        SyncEngine(api, store).pullLoop(scope)

        assertNull(store.entity(scope, "a"))
        assertEquals(2, store.getCursor(scope))
    }

    @Test
    fun pushHandlesPerItemVerdicts() = runTest {
        val api = FakeSyncApi()
        api.pushResponse = PushResponse(scope, listOf(
            MutationResult(mutationId = "m1", status = MutationStatus.APPLIED, entityId = "e1", syncSeq = 10),
            MutationResult(mutationId = "m2", status = MutationStatus.DUPLICATE, entityId = "e2", syncSeq = 11),
            MutationResult(mutationId = "m3", status = MutationStatus.ERROR, entityId = "e3", code = "VALIDATION_FAILED"),
        ))
        val store = InMemoryLocalStore()
        store.enqueueLocalChange(scope, pendingMutation("m1", "e1"))
        store.enqueueLocalChange(scope, pendingMutation("m2", "e2"))
        store.enqueueLocalChange(scope, pendingMutation("m3", "e3"))

        SyncEngine(api, store).pushPending(scope)

        assertEquals(1, api.pushedBatches.size)
        assertEquals(3, api.pushedBatches[0].size, "单批全量推送（≤200 上限内）")
        assertEquals(LocalSyncStatus.SYNCED, store.entity(scope, "e1")?.status)
        assertEquals(10, store.entity(scope, "e1")?.syncSeq)
        assertEquals(LocalSyncStatus.SYNCED, store.entity(scope, "e2")?.status, "duplicate 幂等命中同 applied")
        // m3 → FAILED 死信（协议 §9.2），不再出现在 PENDING 队列、不阻塞循环退出
        assertEquals(LocalSyncStatus.FAILED, store.entity(scope, "e3")?.status)
        assertEquals(0, store.pendingMutations(scope, 10).size)
    }

    @Test
    fun duplicateCreateDiscardsCandidateAndQueue() = runTest {
        val server = JsonObject(mapOf("id" to JsonPrimitive("existing"), "source" to JsonPrimitive("server")))
        val api = FakeSyncApi()
        api.pushResponse = PushResponse(scope, listOf(
            MutationResult(
                mutationId = "create", status = MutationStatus.DUPLICATE, entityId = "existing",
                entityType = "mistake", syncSeq = 8, serverVersion = server, code = "DUPLICATE_MISTAKE",
            ),
        ))
        val store = InMemoryLocalStore()
        store.applyChanges(scope, listOf(pullChange(5, "existing").copy(payload = server)))
        store.enqueueLocalChange(scope, pendingMutation("create", "candidate"))
        store.enqueueLocalChange(scope, pendingMutation("later-edit", "candidate", SyncOps.UPDATE))

        SyncEngine(api, store).pushPending(scope)

        assertEquals(1, api.pushedBatches.size)
        assertNull(store.entity(scope, "candidate"))
        assertEquals(server, store.entity(scope, "existing")?.payload)
        assertEquals(0, store.pendingMutations(scope, 10).size)
    }

    @Test
    fun pushConflictOverwritesWithServerVersionAndSnapshots() = runTest {
        val server = JsonObject(mapOf("id" to JsonPrimitive("e1"), "stem_text" to JsonPrimitive("server")))
        val api = FakeSyncApi()
        api.pushResponse = PushResponse(scope, listOf(
            MutationResult(mutationId = "m1", status = MutationStatus.CONFLICT, entityId = "e1",
                entityType = "mistake", syncSeq = 42, serverVersion = server),
        ))
        val store = InMemoryLocalStore()
        store.enqueueLocalChange(scope, pendingMutation("m1", "e1"))

        SyncEngine(api, store).pushPending(scope)

        assertEquals(server, store.entity(scope, "e1")?.payload, "以 server_version 覆盖本地（§6.3）")
        assertEquals(LocalSyncStatus.SYNCED, store.entity(scope, "e1")?.status)
        assertEquals(1, store.snapshots.size, "本地被覆盖版本应入快照（§6.3）")
    }

    @Test
    fun cursorExpiredTriggersFullRebuild() = runTest {
        val api = FakeSyncApi()
        api.pullScript += { _, _ -> throw CursorExpiredException(scope, minAvailableSeq = 88420) }
        api.pullScript += { s, _ -> PullResponse(s, listOf(pullChange(88420, "fresh")), nextCursor = 88420) }
        val store = InMemoryLocalStore()
        store.setCursor(scope, 100) // 早于服务端保留窗口起点

        SyncEngine(api, store).syncScope(scope)

        assertEquals(listOf(scope to 100L, scope to 0L), api.pullCalls, "410 后应 cursor 归 0 全量重拉（§8.2）")
        assertEquals(88420, store.getCursor(scope))
        assertEquals("fresh", store.entity(scope, "fresh")?.entityId)
    }

    @Test
    fun pendingChangesArePushedBeforeRebuild() = runTest {
        // §8.2：本地未推送的 PENDING 变更先 push 再重建
        val api = FakeSyncApi()
        api.pullScript += { _, _ -> throw CursorExpiredException(scope, minAvailableSeq = 5) }
        api.pullScript += { s, _ -> PullResponse(s, emptyList(), nextCursor = 5) }
        val store = InMemoryLocalStore()
        store.enqueueLocalChange(scope, pendingMutation("m1", "e1"))

        SyncEngine(api, store).syncScope(scope)

        assertEquals(1, api.pushedBatches.size, "重建前应先推完 PENDING")
        assertEquals(5, store.getCursor(scope))
    }

    @Test
    fun cancelledPullDoesNotApplyLateResponse() = runTest {
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val api = FakeSyncApi()
        api.pullScript += { scope, cursor ->
            withContext(NonCancellable) {
                started.complete(Unit)
                release.await()
            }
            PullResponse(scope, listOf(pullChange(1, "old")), nextCursor = cursor + 1)
        }
        val store = InMemoryLocalStore()
        val job = launch { SyncEngine(api, store).pullLoop(scope) }
        started.await()

        job.cancel()
        release.complete(Unit)
        job.join()

        assertEquals(true, job.isCancelled)
        assertNull(store.entity(scope, "old"))
        assertEquals(0, store.getCursor(scope))
    }
}

internal suspend fun assertInFlightConflictPreservesOverlay(
    store: LocalStore,
    enqueue: (PendingMutation) -> Unit,
    delete: Boolean,
) = coroutineScope {
    val scope = SyncScopes.USER_DATA
    val started = CompletableDeferred<Unit>()
    val release = CompletableDeferred<Unit>()
    val api = FakeSyncApi()
    val sent = pendingMutation("sent", "same")
    val newer = pendingMutation("new", "same", if (delete) SyncOps.DELETE else SyncOps.UPDATE)
        .copy(entityType = "mistakes", payload = if (delete) null else JsonObject(mapOf("source" to JsonPrimitive("new"))))
    enqueue(sent)
    api.pushHandler = { s, batch ->
        if (batch.single().mutationId == "sent") {
            started.complete(Unit)
            release.await()
            PushResponse(s, listOf(MutationResult(
                mutationId = "sent", status = MutationStatus.CONFLICT, syncSeq = 20,
                serverVersion = JsonObject(mapOf("source" to JsonPrimitive("server"))),
            )))
        } else {
            assertEquals("new", batch.single().mutationId)
            assertEquals(20, batch.single().baseSeq)
            assertEquals(newer.op, batch.single().op)
            assertEquals(newer.payload, store.getEntity(scope, "same", "mistake")?.payload)
            PushResponse(s, listOf(MutationResult(
                mutationId = "new", status = MutationStatus.APPLIED, entityId = "same", syncSeq = 21,
            )))
        }
    }
    val job = launch { SyncEngine(api, store).pushPending(scope) }
    started.await()
    enqueue(newer)
    release.complete(Unit)
    job.join()
    assertEquals(listOf("sent", "new"), api.pushedBatches.map { it.single().mutationId })
    assertEquals(emptyList(), store.pendingMutations(scope, 20))
}

internal suspend fun assertInFlightPullPreservesOverlays(
    store: LocalStore,
    enqueue: (PendingMutation) -> Unit,
    expires: Boolean,
) = coroutineScope {
    val scope = SyncScopes.USER_DATA
    val started = CompletableDeferred<Unit>()
    val release = CompletableDeferred<Unit>()
    val api = FakeSyncApi()
    store.setCursor(scope, 10)
    enqueue(pendingMutation("failed", "failed"))
    store.markFailed(scope, "failed")
    api.pullScript += { s, _ ->
        started.complete(Unit)
        release.await()
        if (expires) throw CursorExpiredException(s, 20)
        PullResponse(s, listOf("edit", "delete", "dead-delete", "failed").map { pullChange(30, it, entityType = "mistakes") }, nextCursor = 30)
    }
    if (expires) api.pullScript += { s, _ ->
        PullResponse(s, listOf("edit", "delete", "dead-delete", "failed").map { pullChange(30, it, entityType = "mistakes") }, nextCursor = 30)
    }
    val job = launch { SyncEngine(api, store).pullLoop(scope) }
    started.await()
    val edit = pendingMutation("edit", "edit").copy(payload = JsonObject(mapOf("source" to JsonPrimitive("local"))))
    enqueue(edit)
    enqueue(pendingMutation("delete", "delete", SyncOps.DELETE))
    enqueue(pendingMutation("dead-delete", "dead-delete", SyncOps.DELETE))
    store.markFailed(scope, "dead-delete")
    release.complete(Unit)
    job.join()
    assertEquals(if (expires) listOf(scope to 10L, scope to 0L) else listOf(scope to 10L), api.pullCalls)
    assertEquals(edit.payload, store.getEntity(scope, "edit", "mistake")?.payload)
    assertEquals(LocalSyncStatus.PENDING, store.getEntity(scope, "edit", "mistake")?.status)
    assertEquals(LocalSyncStatus.FAILED, store.getEntity(scope, "failed", "mistake")?.status)
    assertNull(store.getEntity(scope, "delete", "mistake"))
    assertNull(store.getEntity(scope, "dead-delete", "mistake"))
    assertEquals(listOf(30L, 30L), store.pendingMutations(scope, 20).map { it.baseSeq })
}
