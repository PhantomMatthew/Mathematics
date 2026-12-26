package com.exercitare.shared.db

import com.exercitare.shared.model.MutationResult
import com.exercitare.shared.model.MutationStatus
import com.exercitare.shared.model.PullResponse
import com.exercitare.shared.model.PushResponse
import com.exercitare.shared.model.SyncOps
import com.exercitare.shared.model.SyncScopes
import com.exercitare.shared.net.CursorExpiredException
import com.exercitare.shared.sync.FakeSyncApi
import com.exercitare.shared.sync.LocalSyncStatus
import com.exercitare.shared.sync.SyncEngine
import com.exercitare.shared.sync.pendingMutation
import com.exercitare.shared.sync.pullChange
import com.exercitare.shared.sync.assertInFlightConflictPreservesOverlay
import com.exercitare.shared.sync.assertInFlightPullPreservesOverlays
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/**
 * 建库 → SyncEngine 全流程走 SQLDelight 实现（jvm sqlite-jdbc 内存库）：
 * pull 落库 / push 队列裁决 / 冲突快照 / 410 重建，语义与 SyncEngineTest（内存实现）对齐。
 */
class SqlDelightLocalStoreTest {

    private val scope = SyncScopes.USER_DATA

    private lateinit var driver: app.cash.sqldelight.db.SqlDriver
    private lateinit var store: SqlDelightLocalStore

    @BeforeTest
    fun setUp() {
        driver = createSyncDriver(":memory:")
        store = SqlDelightLocalStore(SyncDatabase(driver))
    }

    @AfterTest
    fun tearDown() {
        driver.close()
    }

    @Test
    fun inFlightConflictRetainsNewEdit() = runTest {
        assertInFlightConflictPreservesOverlay(store, { store.enqueueLocalChange(scope, it) }, false)
        assertEquals(pendingMutation("sent", "same").payload.toString(), store.snapshots(scope, "same").single().payload)
    }

    @Test
    fun inFlightConflictRetainsNewDelete() = runTest {
        assertInFlightConflictPreservesOverlay(store, { store.enqueueLocalChange(scope, it) }, true)
    }

    @Test
    fun inFlightPullRetainsLocalOverlays() = runTest {
        assertInFlightPullPreservesOverlays(store, { store.enqueueLocalChange(scope, it) }, false)
    }

    @Test
    fun inFlightExpiredPullRetainsLocalOverlays() = runTest {
        assertInFlightPullPreservesOverlays(store, { store.enqueueLocalChange(scope, it) }, true)
        assertEquals(mapOf(scope to 2L), store.deadMutationCounts())
    }

    @Test
    fun conflictAcknowledgesOnlyOneMutationAndPreservesTypedIdentity() = runTest {
        val sent = pendingMutation("sent", "same")
        val newer = pendingMutation("new", "same").copy(payload = JsonObject(mapOf("source" to JsonPrimitive("new"))))
        store.enqueueLocalChange(scope, sent)
        store.enqueueLocalChange(scope, newer)
        store.enqueueLocalChange(scope, pendingMutation("tag", "same").copy(entityType = "tag"))
        store.enqueueLocalChange(SyncScopes.REVIEW_DATA, pendingMutation("review", "same").copy(entityType = "review_log"))
        store.applyConflict(scope, "mistake", "same", sent.payload,
            JsonObject(mapOf("source" to JsonPrimitive("server"))), 20, mutationId = "sent")

        assertEquals(listOf("new", "tag"), store.pendingMutations(scope, 20).map { it.mutationId })
        assertEquals(listOf(20L, 0L), store.pendingMutations(scope, 20).map { it.baseSeq })
        assertEquals(newer.payload, store.getEntity(scope, "same", "mistake")?.payload)
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(scope, "same", "tag")?.status)
        assertEquals(1, store.pendingMutations(SyncScopes.REVIEW_DATA, 20).size)
        assertEquals(sent.payload.toString(), store.snapshots(scope, "same").single().payload)
        store.markSynced(scope, "tag", "same", 9)
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(scope, "same", "mistake")?.status)
        assertEquals(20, store.getEntity(scope, "same", "mistake")?.syncSeq)
    }

    @Test
    fun olderAcknowledgmentsPreservePendingAndDeadState() = runTest {
        store.enqueueLocalChange(scope, pendingMutation("old", "same"))
        store.enqueueLocalChange(scope, pendingMutation("new", "same").copy(entityType = "mistakes"))
        store.applyChanges(scope, listOf(pullChange(30, "same")))
        store.markSynced(scope, "old", "same", 20)
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(scope, "same", "mistake")?.status)
        assertEquals(30, store.pendingMutations(scope, 20).single().baseSeq)
        store.enqueueLocalChange(scope, pendingMutation("old2", "same"))
        store.markFailed(scope, "new")
        store.markSynced(scope, "old2", "same", 21)
        assertEquals(LocalSyncStatus.FAILED, store.getEntity(scope, "same", "mistake")?.status)
        assertEquals(30, store.getEntity(scope, "same", "mistake")?.syncSeq)
        store.applyChanges(scope, listOf(pullChange(22, "same", SyncOps.DELETE)))
        assertNotNull(store.getEntity(scope, "same", "mistake"))
        store.rebuildScope(scope)
        assertEquals(mapOf(scope to 1L), store.deadMutationCounts())
        assertEquals(LocalSyncStatus.FAILED, store.getEntity(scope, "same", "mistake")?.status)
    }

    @Test
    fun rebuildPreservesSnapshotsAndTombstoneConflictsDoNotResurrect() = runTest {
        store.enqueueLocalChange(scope, pendingMutation("sent", "same"))
        store.applyConflict(scope, "mistake", "same", null,
            JsonObject(mapOf("deleted_at" to JsonPrimitive("2026-10-28T00:00:00Z"))), 20, mutationId = "sent")
        assertNull(store.getEntity(scope, "same", "mistake"))
        store.applyChanges(scope, listOf(pullChange(30, "clean")))
        store.applyChanges(scope, listOf(pullChange(10, "clean", SyncOps.DELETE)))
        assertEquals(30, store.getEntity(scope, "clean", "mistake")?.syncSeq)
        store.rebuildScope(scope)
        assertNull(store.getEntity(scope, "clean", "mistake"))
        assertEquals(1, store.snapshots(scope, "same").size)
        store.clearScope(scope)
        assertEquals(emptyList(), store.pendingMutations(scope, 20))
    }

    @Test
    fun pullPersistsEntitiesAndAdvancesCursorThroughPages() = runTest {
        val api = FakeSyncApi()
        api.pullScript += { s, _ -> PullResponse(s, listOf(pullChange(1, "a"), pullChange(2, "b")), nextCursor = 2, hasMore = true) }
        api.pullScript += { s, _ -> PullResponse(s, listOf(pullChange(3, "c")), nextCursor = 3, hasMore = false) }

        SyncEngine(api, store).pullLoop(scope)

        assertEquals(3, store.getCursor(scope))
        assertEquals(listOf(scope to 0L, scope to 2L), api.pullCalls)
        for (id in listOf("a", "b", "c")) {
            val e = store.getEntity(scope, id)
            assertNotNull(e, "pull 变更应落库（$id）")
            assertEquals(LocalSyncStatus.SYNCED, e.status)
        }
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
        store.applyChanges(scope, listOf(pullChange(5, "existing").copy(payload = server)))
        store.enqueueLocalChange(scope, pendingMutation("create", "candidate"))
        store.enqueueLocalChange(scope, pendingMutation("later-edit", "candidate", SyncOps.UPDATE))

        SyncEngine(api, store).pushPending(scope)

        assertEquals(1, api.pushedBatches.size)
        assertNull(store.getEntity(scope, "candidate"))
        assertEquals(server, store.getEntity(scope, "existing")?.payload)
        assertEquals(0, store.pendingMutations(scope, 10).size)
    }

    @Test
    fun pullAppliesDeleteAsTombstone() = runTest {
        val api = FakeSyncApi()
        api.pullScript += { s, _ -> PullResponse(s, listOf(pullChange(1, "a"), pullChange(2, "a", SyncOps.DELETE)), nextCursor = 2) }

        SyncEngine(api, store).pullLoop(scope)

        assertNull(store.getEntity(scope, "a"))
        assertEquals(2, store.getCursor(scope))
    }

    @Test
    fun pushHandlesPerItemVerdictsAndDeadLetter() = runTest {
        val api = FakeSyncApi()
        api.pushResponse = PushResponse(scope, listOf(
            MutationResult(mutationId = "m1", status = MutationStatus.APPLIED, entityId = "e1", syncSeq = 10),
            MutationResult(mutationId = "m2", status = MutationStatus.DUPLICATE, entityId = "e2", syncSeq = 11),
            MutationResult(mutationId = "m3", status = MutationStatus.ERROR, entityId = "e3", code = "VALIDATION_FAILED"),
        ))
        store.enqueueLocalChange(scope, pendingMutation("m1", "e1"))
        store.enqueueLocalChange(scope, pendingMutation("m2", "e2"))
        store.enqueueLocalChange(scope, pendingMutation("m3", "e3"))

        SyncEngine(api, store).pushPending(scope)

        assertEquals(1, api.pushedBatches.size)
        assertEquals(LocalSyncStatus.SYNCED, store.getEntity(scope, "e1")?.status)
        assertEquals(10, store.getEntity(scope, "e1")?.syncSeq)
        assertEquals(LocalSyncStatus.SYNCED, store.getEntity(scope, "e2")?.status, "duplicate 幂等命中同 applied")
        // error → 死信（mutations.status=DEAD，实体 FAILED），不再出现在 PENDING 队列
        assertEquals(LocalSyncStatus.FAILED, store.getEntity(scope, "e3")?.status)
        assertEquals(0, store.pendingMutations(scope, 10).size)
    }

    @Test
    fun pushConflictSnapshotsLocalAndOverwritesWithServerVersion() = runTest {
        val server = JsonObject(mapOf("id" to JsonPrimitive("e1"), "stem_text" to JsonPrimitive("server")))
        val api = FakeSyncApi()
        api.pushResponse = PushResponse(scope, listOf(
            MutationResult(mutationId = "m1", status = MutationStatus.CONFLICT, entityId = "e1",
                entityType = "mistake", syncSeq = 42, serverVersion = server),
        ))
        store.enqueueLocalChange(scope, pendingMutation("m1", "e1"))

        SyncEngine(api, store).pushPending(scope)

        assertEquals(server, store.getEntity(scope, "e1")?.payload, "以 server_version 覆盖本地（§6.3）")
        assertEquals(LocalSyncStatus.SYNCED, store.getEntity(scope, "e1")?.status)
        val snapshots = store.snapshots(scope, "e1")
        assertEquals(1, snapshots.size, "本地被覆盖版本应入快照（§6.3）")
        assertEquals(42, snapshots[0].replaced_by_seq)
        assertEquals(0, store.pendingMutations(scope, 10).size, "冲突裁决后该实体 mutation 出队")
    }

    @Test
    fun cursorExpiredPushesPendingThenRebuildsFromZero() = runTest {
        val api = FakeSyncApi()
        api.pullScript += { _, _ -> throw CursorExpiredException(scope, minAvailableSeq = 5) }
        api.pullScript += { s, _ -> PullResponse(s, listOf(pullChange(5, "fresh")), nextCursor = 5) }
        store.setCursor(scope, 100) // 早于服务端保留窗口起点
        store.enqueueLocalChange(scope, pendingMutation("m1", "e1"))

        SyncEngine(api, store).syncScope(scope)

        assertEquals(1, api.pushedBatches.size, "重建前应先推完 PENDING（§8.2）")
        assertEquals(listOf(scope to 100L, scope to 0L), api.pullCalls, "410 后 cursor 归 0 全量重拉")
        assertEquals(5, store.getCursor(scope))
        assertEquals("fresh", store.getEntity(scope, "fresh")?.entityId)
    }

    @Test
    fun localDeleteMutationRemovesLocalRow() = runTest {
        val api = FakeSyncApi()
        api.pullScript += { s, _ -> PullResponse(s, listOf(pullChange(1, "a")), nextCursor = 1) }
        SyncEngine(api, store).pullLoop(scope)
        assertNotNull(store.getEntity(scope, "a"))

        store.enqueueLocalChange(scope, pendingMutation("m-del", "a", op = SyncOps.DELETE))

        assertNull(store.getEntity(scope, "a"), "本地删除应立即移除本地行（tombstone 语义）")
        assertEquals(1, store.pendingMutations(scope, 10).size, "删除 mutation 仍在 PENDING 队列")
    }

    @Test
    fun unknownEntityTypeIsIgnoredAndCursorAdvances() = runTest {
        // §10：新增 entity_type 旧客户端忽略，游标照常前进
        val api = FakeSyncApi()
        api.pullScript += { s, _ ->
            PullResponse(s, listOf(pullChange(7, "x", entityType = "future_entity")), nextCursor = 7)
        }

        SyncEngine(api, store).pullLoop(scope)

        assertEquals(7, store.getCursor(scope))
        assertNull(store.getEntity(scope, "x"))
    }

    @Test
    fun createLocalMistakeWritesPendingRowAndMutationInOneTransaction() = runTest {
        val m = store.createLocalMistake(subjectId = 1, difficulty = 3, objectKey = "u1/2026-10/abc.jpg", id = "m-cap")

        assertEquals("m-cap", m.id)
        assertEquals("NONE", m.ocrStatus, "初始 NONE；服务端建单后置 RECOGNIZING，随下行覆盖")
        assertEquals("capture", m.source)
        assertEquals(listOf("u1/2026-10/abc.jpg"), m.content.images)

        // 实体行 PENDING（§9.2），浏览读路径可见
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(scope, "m-cap")?.status)
        assertEquals(listOf("m-cap"), store.fetchMistakes().map { it.id })

        // mutation 入队：scope=user_data entity_type=mistake op=create，payload 全量字段（§4.1）
        val pending = store.pendingMutations(scope, 10)
        assertEquals(1, pending.size)
        val mutation = pending[0]
        assertEquals("mistake", mutation.entityType)
        assertEquals("m-cap", mutation.entityId)
        assertEquals(SyncOps.CREATE, mutation.op)
        val payload = mutation.payload!!
        assertEquals(1, payload["subject_id"]!!.jsonPrimitive.int)
        assertEquals(3, payload["difficulty"]!!.jsonPrimitive.int)
        assertEquals("capture", payload["source"]!!.jsonPrimitive.content)
        val content = payload["content"]!!.jsonObject
        assertEquals("", content["stem_text"]!!.jsonPrimitive.content)
        assertEquals("u1/2026-10/abc.jpg", content["images"]!!.jsonArray[0].jsonPrimitive.content)
        assertEquals(0, payload["kp_ids"]!!.jsonArray.size)
        assertEquals(0, payload["tag_ids"]!!.jsonArray.size)
    }

    @Test
    fun createLocalMistakeIsIdempotentForSameId() = runTest {
        store.createLocalMistake(subjectId = 1, difficulty = 3, objectKey = "k1.jpg", id = "m-cap")

        // 同 id 重复调用（重试/重复回调）视为成功：不产生第二行、不重复入队
        val again = store.createLocalMistake(subjectId = 2, difficulty = 5, objectKey = "k2.jpg", id = "m-cap")

        assertEquals(1, store.fetchMistakes().size)
        assertEquals(1, store.pendingMutations(scope, 10).size)
        assertEquals(1, again.subjectId, "返回既有记录")
        assertEquals(listOf("k1.jpg"), again.content.images)
    }
}
