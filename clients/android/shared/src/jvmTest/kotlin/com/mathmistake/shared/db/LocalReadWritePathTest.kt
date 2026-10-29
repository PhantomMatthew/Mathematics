package com.mathmistake.shared.db

import com.mathmistake.shared.model.PullChange
import com.mathmistake.shared.model.SyncOps
import com.mathmistake.shared.model.SyncScopes
import com.mathmistake.shared.review.Grade
import com.mathmistake.shared.review.Mastery
import com.mathmistake.shared.sync.LocalSyncStatus
import com.mathmistake.shared.time.UtcTime
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Repository 读路径与本地复习评分落库（jvm sqlite-jdbc 内存库）：
 * fetchMistakes / fetchDueReviewItems（本地生成今日队列）/ recordLocalReview（离线优先单事务），
 * 语义对齐 iOS GRDBLocalStore+Queries.swift。
 */
class LocalReadWritePathTest {

    private val userData = SyncScopes.USER_DATA
    private val reviewData = SyncScopes.REVIEW_DATA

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

    @Test
    fun fetchMistakesReadsLocalRowsAndExcludesTombstones() = runTest {
        seedMistake(1, "m1", stem = "题一")
        seedMistake(2, "m2", stem = "题二")

        val all = store.fetchMistakes()
        assertEquals(2, all.size)
        assertEquals("m2", all[0].id, "按写入序倒序（最新在前）")
        assertEquals("题一", all[1].content.stemText)

        // 删除为整行移除（tombstone，§5.2）：不再出现在本地列表
        store.applyChanges(userData, listOf(pullChange(3, "m1", op = SyncOps.DELETE, entityType = "mistake")))
        assertEquals(listOf("m2"), store.fetchMistakes().map { it.id })
    }

    @Test
    fun dueReviewItemsFiltersOrdersAndJoinsMistakes() = runTest {
        seedMistake(1, "m1", stem = "题一")
        seedMistake(2, "m2", stem = "题二")
        seedMistake(3, "m3", stem = "题三")
        seedPlan(4, "p1", "m1", nextReviewAtSec = NOW - 3600) // 到期
        seedPlan(5, "p2", "m2", nextReviewAtSec = NOW + 3600) // 未到期
        seedPlan(6, "p3", "m3", nextReviewAtSec = NOW - 7200) // 到期且更早

        val items = store.fetchDueReviewItems(nowIso())

        assertEquals(listOf("p3", "p1"), items.map { it.plan.id }, "到期项按 next_review_at 升序")
        assertEquals("m3", items[0].mistake?.id, "JOIN 出错题内容")
        assertEquals("题一", items[1].mistake?.content?.stemText)
    }

    @Test
    fun dueReviewItemsExcludesDeletedMistakeAndHonorsLimit() = runTest {
        seedMistake(1, "m1")
        seedPlan(2, "p1", "m1", nextReviewAtSec = NOW - 7200)
        seedPlan(3, "p2", "m-gone", nextReviewAtSec = NOW - 3600) // mistake 不存在（已删）
        seedPlan(4, "p3", "m1", nextReviewAtSec = NOW - 1000)

        assertEquals(listOf("p1"), store.fetchDueReviewItems(nowIso(), limit = 1).map { it.plan.id }, "limit 生效")
        assertEquals(listOf("p1", "p3"), store.fetchDueReviewItems(nowIso()).map { it.plan.id }, "已删错题的 plan 不进入队列")
    }

    @Test
    fun recordLocalReviewRewritesPlanAndEnqueuesLogInOneTransaction() = runTest {
        seedMistake(1, "m1")
        seedPlan(2, "p1", "m1", nextReviewAtSec = NOW) // interval 1.0 / ease 2.5 / 全 0

        val next = store.recordLocalReview("p1", "m1", Grade.REMEMBERED, durationMs = 1500)

        // ReviewEngine 语义（spec）：REMEMBERED → interval=1.0*2.5=2.5，review_count=1，连续记住=1
        assertEquals(2.5, next.intervalDays)
        assertEquals(1, next.reviewCount)
        assertEquals(1, next.consecutiveRemembered)
        assertEquals(Mastery.REVIEWING, next.mastery)

        // plan 本地回写（本地视图；服务端权威等 sync 下行覆盖，§6.1）
        val plan = store.getEntity(reviewData, "p1")!!
        val saved = Json.decodeFromString<com.mathmistake.shared.model.ReviewPlan>(plan.payload.toString())
        assertEquals(2.5, saved.intervalDays)
        assertEquals(1, saved.reviewCount)
        assertEquals(1, saved.consecutiveRemembered)
        assertEquals("REVIEWING", saved.mastery)
        assertEquals(UtcTime.formatEpochSec(NOW + 216_000), saved.nextReviewAt, "next_review_at = now + 2.5 天")

        // review_log 落库 PENDING + mutation 入队（entity_type=review_logs, op=create，§7 append-only）
        val pending = store.pendingMutations(reviewData, 10)
        assertEquals(1, pending.size)
        val m = pending[0]
        assertEquals("review_logs", m.entityType)
        assertEquals(SyncOps.CREATE, m.op)
        assertEquals(UtcTime.formatEpochSec(NOW), m.clientUpdatedAt)
        val payload = m.payload!!
        assertEquals("p1", payload["plan_id"]?.toString()?.trim('"'))
        assertEquals("m1", payload["mistake_id"]?.toString()?.trim('"'))
        assertEquals("REMEMBERED", payload["grade"]?.toString()?.trim('"'))
        assertEquals("1500", payload["duration_ms"]?.toString())
        assertEquals(UtcTime.formatEpochSec(NOW), payload["reviewed_at"]?.toString()?.trim('"'))
        assertEquals(m.entityId, payload["id"]?.toString()?.trim('"'), "log id 与 mutation entity_id 一致")

        val logEntity = store.getEntity(reviewData, m.entityId)!!
        assertEquals("review_log", logEntity.entityType)
        assertEquals(LocalSyncStatus.PENDING, logEntity.status)
    }

    @Test
    fun recordLocalReviewForgotDemotesAndResetsStreak() = runTest {
        seedMistake(1, "m1")
        seedPlan(
            2, "p1", "m1", nextReviewAtSec = NOW,
            intervalDays = 6.3, reviewCount = 5, lapseCount = 1, consecutiveRemembered = 3, mastery = "MASTERED",
        )

        val next = store.recordLocalReview("p1", "m1", Grade.FORGOT)

        // spec：FORGOT → interval=1.0，lapse+1，连续清零，MASTERED→REVIEWING 阶梯回退
        assertEquals(1.0, next.intervalDays)
        assertEquals(6, next.reviewCount)
        assertEquals(2, next.lapseCount)
        assertEquals(0, next.consecutiveRemembered)
        assertEquals(Mastery.REVIEWING, next.mastery)
    }

    @Test
    fun recordLocalReviewThrowsWhenPlanMissing() = runTest {
        assertFailsWith<IllegalStateException> {
            store.recordLocalReview("p-missing", "m1", Grade.FUZZY)
        }
        assertTrue(store.pendingMutations(reviewData, 10).isEmpty(), "失败不应残留 mutation")
        assertNull(store.getEntity(reviewData, "p-missing"))
    }

    // ---------- 种子数据 ----------

    private suspend fun seedMistake(seq: Long, id: String, stem: String = "") {
        val payload = """{"id":"$id","subject_id":1,"content":{"stem_text":"$stem"},"mastery":"UNMASTERED"}"""
        store.applyChanges(userData, listOf(pullChange(seq, id, entityType = "mistake", payload = payload)))
    }

    private suspend fun seedPlan(
        seq: Long,
        id: String,
        mistakeId: String,
        nextReviewAtSec: Long,
        intervalDays: Double = 1.0,
        reviewCount: Int = 0,
        lapseCount: Int = 0,
        consecutiveRemembered: Int = 0,
        mastery: String = "UNMASTERED",
    ) {
        val payload = """{"id":"$id","mistake_id":"$mistakeId","next_review_at":"${UtcTime.formatEpochSec(nextReviewAtSec)}",""" +
            """"interval_days":$intervalDays,"ease_factor":2.5,"review_count":$reviewCount,""" +
            """"lapse_count":$lapseCount,"consecutive_remembered":$consecutiveRemembered,"mastery":"$mastery"}"""
        store.applyChanges(reviewData, listOf(pullChange(seq, id, entityType = "review_plan", payload = payload)))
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

    private fun nowIso(): String = UtcTime.formatEpochSec(NOW)

    private companion object {
        const val NOW = 1_800_000_000L
    }
}
