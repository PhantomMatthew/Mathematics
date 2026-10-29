package com.mathmistake.shared.db

import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.model.PullChange
import com.mathmistake.shared.model.SyncOps
import com.mathmistake.shared.model.SyncScopes
import com.mathmistake.shared.model.Tag
import com.mathmistake.shared.sync.FakeSyncApi
import com.mathmistake.shared.sync.LocalSyncStatus
import com.mathmistake.shared.sync.SyncEngine
import com.mathmistake.shared.time.UtcTime
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * 标签读写路径（jvm sqlite-jdbc 内存库）：
 * fetchTags 全量读（sort_order+name 排序、系统预置判定）/ createLocalTag / renameLocalTag /
 * deleteLocalTag / updateLocalMistake（打标 tag_ids 全量替换）/ tag 同步双向（pull 下行可读 +
 * 本地 create 经 SyncEngine push 上行后 SYNCED）/ tag delete 下行（软删事件 payload=null 删行、
 * 幂等、delete 后同 id upsert 复活）。
 * payload 字段对齐后端：下行 = tags 整行（user_id NULL 即系统预置），上行 = tagPayload {name, type, sort_order}。
 */
class TagReadWritePathTest {

    private val userData = SyncScopes.USER_DATA

    private lateinit var driver: app.cash.sqldelight.db.SqlDriver
    private lateinit var store: SqlDelightLocalStore

    @BeforeTest
    fun setUp() {
        driver = createSyncDriver(":memory:")
        store = SqlDelightLocalStore(SyncDatabase(driver), nowEpochSec = { NOW })
    }

    @AfterTest
    fun tearDown() {
        driver.close()
    }

    // ---------- 读路径 ----------

    @Test
    fun pulledTagsAreDecodedAndSortedWithSystemFlag() = runTest {
        store.applyChanges(
            userData,
            listOf(
                // 系统预置（服务端 user_id NULL → JSON null）
                pullChange(1, "t-cause", entityType = "tag",
                    payload = """{"id":"t-cause","user_id":null,"name":"概念不清","type":"CAUSE","sort_order":1}"""),
                pullChange(2, "t-user", entityType = "tag",
                    payload = """{"id":"t-user","user_id":"u1","name":"期中复习","type":"CUSTOM","sort_order":10}"""),
                pullChange(3, "t-cause2", entityType = "tag",
                    payload = """{"id":"t-cause2","user_id":null,"name":"粗心","type":"CAUSE","sort_order":0}"""),
            ),
        )

        val tags = store.fetchTags()
        assertEquals(listOf("t-cause2", "t-cause", "t-user"), tags.map { it.id }, "按 sort_order + name 排序")
        assertTrue(tags[0].isSystem && tags[1].isSystem, "user_id=null → 系统预置")
        assertFalse(tags[2].isSystem, "user_id 非空 → 用户标签")
        assertEquals("CAUSE", tags[1].type)
        assertEquals(LocalSyncStatus.SYNCED, store.getEntity(userData, "t-user")?.status)
    }

    @Test
    fun pulledTagDeleteRemovesRow() = runTest {
        store.applyChanges(
            userData,
            listOf(pullChange(1, "t1", entityType = "tag", payload = """{"id":"t1","user_id":"u1","name":"旧"}""")),
        )
        store.applyChanges(userData, listOf(pullChange(2, "t1", op = SyncOps.DELETE, entityType = "tag")))
        assertEquals(emptyList(), store.fetchTags(), "tags 硬删：下行 delete 整行移除")
    }

    @Test
    fun pulledTagDeleteIsNullPayloadSafeAndIdempotent() = runTest {
        seedTag(3, "t1", name = "旧", userId = "u1")

        // 软删下行事件：payload=null，按 entity_id 删行；同一 delete 重复下发（重拉/重试）幂等不报错
        val delete = pullChange(4, "t1", op = SyncOps.DELETE, entityType = "tag")
        assertNull(delete.payload, "delete 事件无 payload")
        store.applyChanges(userData, listOf(delete))
        store.applyChanges(userData, listOf(delete))
        // 删除从未存在过的 id（如重建期间乱序到达）同样不报错
        store.applyChanges(userData, listOf(pullChange(5, "t-never", op = SyncOps.DELETE, entityType = "tag")))

        assertEquals(emptyList(), store.fetchTags())
        assertNull(store.getEntity(userData, "t1"), "delete 后实体反查不到")
    }

    @Test
    fun tagResurrectedByUpsertAfterDelete() = runTest {
        seedTag(1, "t1", name = "旧", userId = "u1")
        store.applyChanges(userData, listOf(pullChange(2, "t1", op = SyncOps.DELETE, entityType = "tag")))
        assertEquals(emptyList(), store.fetchTags())

        // tombstone 复活：下行恢复 upsert 同 id，无需特殊处理（DELETE 是整行移除，upsert 即 INSERT OR REPLACE）
        store.applyChanges(
            userData,
            listOf(pullChange(3, "t1", entityType = "tag",
                payload = """{"id":"t1","user_id":"u1","name":"复活","type":"CUSTOM","sort_order":0}""")),
        )

        val tag = store.fetchTags().single()
        assertEquals("复活", tag.name)
        assertEquals(LocalSyncStatus.SYNCED, store.getEntity(userData, "t1")?.status)
        assertEquals(3, store.getEntity(userData, "t1")?.syncSeq)
    }

    // ---------- 标签 CRUD（本地 PENDING + mutation 入队，§4.1/§9.2） ----------

    @Test
    fun createLocalTagPersistsPendingAndEnqueuesCreateMutation() = runTest {
        seedTag(1, "t-preset", name = "粗心", userId = null, sortOrder = 3)

        val tag = store.createLocalTag("计算失误")

        assertEquals("计算失误", tag.name)
        assertEquals("CUSTOM", tag.type, "本地新建统一 CUSTOM（服务端上行空串兜底一致）")
        assertEquals(4, tag.sortOrder, "新建排在既有最大 sort_order 之后")
        assertFalse(tag.isSystem, "本地行 user_id 置空串（非 null），未下行前不误判为系统预置")
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(userData, tag.id)?.status)
        assertEquals(listOf(tag.id), store.fetchTags().map { it.id }.filter { it == tag.id })

        // 上行 mutation payload 对齐后端 tagPayload：{name, type, sort_order}
        val pending = store.pendingMutations(userData, 10).single()
        assertEquals("tag", pending.entityType)
        assertEquals(SyncOps.CREATE, pending.op)
        assertEquals(0, pending.baseSeq)
        val payload = pending.payload!!
        assertEquals("计算失误", payload["name"]!!.jsonPrimitive.content)
        assertEquals("CUSTOM", payload["type"]!!.jsonPrimitive.content)
        assertEquals("4", payload["sort_order"]!!.jsonPrimitive.content)
    }

    @Test
    fun createLocalTagIsIdempotentOnSameId() = runTest {
        val first = store.createLocalTag("易错点", id = "t-fixed")
        val second = store.createLocalTag("另一个名", id = "t-fixed")

        assertEquals(first.name, second.name, "同 id 幂等命中，返回既有记录")
        assertEquals(1, store.pendingMutations(userData, 10).size, "不重复入队")
    }

    @Test
    fun renameLocalTagRewritesPayloadAndEnqueuesUpdateMutation() = runTest {
        seedTag(7, "t1", name = "旧名", userId = "u1", sortOrder = 2)

        val updated = store.renameLocalTag("t1", "新名")

        assertEquals("新名", updated.name)
        assertEquals(UtcTime.formatEpochSec(NOW), updated.updatedAt)
        assertEquals("新名", store.fetchTags().single().name, "本地读即时反映")
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(userData, "t1")?.status)

        val pending = store.pendingMutations(userData, 10).single()
        assertEquals("tag", pending.entityType)
        assertEquals(SyncOps.UPDATE, pending.op)
        assertEquals(7, pending.baseSeq, "base_seq 取本地已知的该实体最大 sync_seq")
        assertEquals("新名", pending.payload!!["name"]!!.jsonPrimitive.content)
    }

    @Test
    fun deleteLocalTagRemovesRowAndEnqueuesDeleteMutation() = runTest {
        seedTag(5, "t1", name = "待删", userId = "u1")

        store.deleteLocalTag("t1")

        assertEquals(emptyList(), store.fetchTags())
        val pending = store.pendingMutations(userData, 10).single()
        assertEquals("tag", pending.entityType)
        assertEquals(SyncOps.DELETE, pending.op)
        assertEquals(5, pending.baseSeq)
        assertNull(pending.payload, "delete op 无需 payload")
    }

    @Test
    fun renameOrDeleteMissingTagThrows() = runTest {
        assertFailsWith<IllegalStateException> { store.renameLocalTag("t-x", "名") }
        assertFailsWith<IllegalStateException> { store.deleteLocalTag("t-x") }
        assertTrue(store.pendingMutations(userData, 10).isEmpty(), "失败不应残留 mutation")
    }

    // ---------- 打标（错题 update mutation，tag_ids 全量替换，§4.1） ----------

    @Test
    fun updateLocalMistakeReplacesTagIdsAndEnqueuesUpdateMutation() = runTest {
        store.applyChanges(
            userData,
            listOf(
                pullChange(9, "m1", entityType = "mistake",
                    payload = """{"id":"m1","subject_id":1,"content":{"stem_text":"题一"},"tag_ids":["t-old"],"kp_ids":[11]}"""),
            ),
        )
        val current = store.fetchMistakes().single()

        val updated = store.updateLocalMistake(current.copy(tagIds = listOf("t-a", "t-b")))

        assertEquals(listOf("t-a", "t-b"), updated.tagIds)
        assertEquals(UtcTime.formatEpochSec(NOW), updated.updatedAt)
        assertEquals(listOf("t-a", "t-b"), store.fetchMistakes().single().tagIds, "本地读即时反映（§9.2）")
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(userData, "m1")?.status)

        // update mutation：payload 全量字段（§4.1 非 diff），tag_ids 全量替换
        val pending = store.pendingMutations(userData, 10).single()
        assertEquals("mistake", pending.entityType)
        assertEquals(SyncOps.UPDATE, pending.op)
        assertEquals(9, pending.baseSeq)
        val payload = pending.payload!!
        assertEquals(listOf("t-a", "t-b"), payload["tag_ids"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals(1, payload["subject_id"]!!.jsonPrimitive.content.toInt())
        assertEquals("11", payload["kp_ids"]!!.jsonArray.single().jsonPrimitive.content)
        assertEquals("题一", (payload["content"] as JsonObject)["stem_text"]!!.jsonPrimitive.content)
    }

    @Test
    fun updateLocalMistakeThrowsWhenMissing() = runTest {
        assertFailsWith<IllegalStateException> {
            store.updateLocalMistake(Mistake(id = "m-missing"))
        }
        assertTrue(store.pendingMutations(userData, 10).isEmpty())
    }

    // ---------- tag 同步双向（真实库 + SyncEngine + FakeSyncApi） ----------

    @Test
    fun tagRoundTripsThroughSyncEnginePush() = runTest {
        // 下行：pull tag 落库可读（见 pulledTagsAreDecodedAndSortedWithSystemFlag），
        // 这里覆盖上行：本地 create → SyncEngine push → applied → 出队并 SYNCED
        val tag = store.createLocalTag("冲刺")
        val api = FakeSyncApi()

        SyncEngine(api, store).pushPending(userData)

        val pushed = api.pushedBatches.single().single()
        assertEquals("tag", pushed.entityType)
        assertEquals(SyncOps.CREATE, pushed.op)
        assertEquals(tag.id, pushed.entityId)
        assertEquals("冲刺", pushed.payload!!["name"]!!.jsonPrimitive.content)
        assertEquals(LocalSyncStatus.SYNCED, store.getEntity(userData, tag.id)?.status)
        assertTrue(store.pendingMutations(userData, 10).isEmpty(), "applied 后出队")

        // 下行服务端权威版本（含真实 user_id）覆盖本地行
        store.applyChanges(
            userData,
            listOf(
                pullChange(20, tag.id, entityType = "tag",
                    payload = """{"id":"${tag.id}","user_id":"u1","name":"冲刺","type":"CUSTOM","sort_order":0}"""),
            ),
        )
        val pulled = store.fetchTags().single()
        assertEquals("u1", pulled.userId)
        assertFalse(pulled.isSystem)
        assertNotEquals(LocalSyncStatus.PENDING, store.getEntity(userData, tag.id)?.status)
    }

    // ---------- 种子数据 ----------

    private suspend fun seedTag(seq: Long, id: String, name: String, userId: String?, sortOrder: Int = 0) {
        val userIdField = userId?.let { """"$it"""" } ?: "null"
        val payload = """{"id":"$id","user_id":$userIdField,"name":"$name","type":"CUSTOM","sort_order":$sortOrder}"""
        store.applyChanges(userData, listOf(pullChange(seq, id, entityType = "tag", payload = payload)))
    }

    private fun pullChange(seq: Long, id: String, op: String = SyncOps.UPSERT, entityType: String, payload: String? = null) =
        PullChange(
            syncSeq = seq,
            entityType = entityType,
            entityId = id,
            op = op,
            updatedAt = UtcTime.formatEpochSec(NOW),
            payload = payload?.let { Json.parseToJsonElement(it) as JsonObject },
        )

    private companion object {
        const val NOW = 1_800_000_000L
    }
}
