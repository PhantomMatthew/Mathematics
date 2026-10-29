package com.mathmistake.shared.repository

import com.mathmistake.shared.auth.TokenStore
import com.mathmistake.shared.db.SqlDelightLocalStore
import com.mathmistake.shared.db.SyncDatabase
import com.mathmistake.shared.db.createSyncDriver
import com.mathmistake.shared.model.BatchAction
import com.mathmistake.shared.model.BatchItemStatus
import com.mathmistake.shared.model.MistakeContent
import com.mathmistake.shared.model.PullChange
import com.mathmistake.shared.model.SyncOps
import com.mathmistake.shared.model.SyncScopes
import com.mathmistake.shared.model.TokenPair
import com.mathmistake.shared.net.ApiClient
import com.mathmistake.shared.sync.SyncEngine
import com.mathmistake.shared.sync.SyncScheduler
import com.mathmistake.shared.time.UtcTime
import com.mathmistake.shared.ui.TagRuleException
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.HttpStatusCode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 离线优先的归档/批量/标签级联与死信错误码（本地库 + 同步队列语义）。 */
class TagBatchArchiveTest {
    private lateinit var driver: app.cash.sqldelight.db.SqlDriver
    private lateinit var store: SqlDelightLocalStore
    private lateinit var repo: AppRepository
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    private class MemTokens(var tokens: TokenPair? = null) : TokenStore {
        override suspend fun load(): TokenPair? = tokens
        override suspend fun save(tokens: TokenPair) { this.tokens = tokens }
        override suspend fun clear() { tokens = null }
    }

    @BeforeTest
    fun setUp() {
        driver = createSyncDriver(":memory:")
        store = SqlDelightLocalStore(SyncDatabase(driver), nowEpochSec = { NOW })
        val tokens = MemTokens()
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokens, engine = MockEngine { respond("", HttpStatusCode.NoContent) }, sleeper = {})
        repo = AppRepository(api, store, SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000), tokens, nowEpochSec = { NOW })
    }

    @AfterTest
    fun tearDown() {
        driver.close()
    }

    private fun pull(seq: Long, id: String, type: String, payload: String) = PullChange(
        syncSeq = seq, entityType = type, entityId = id, op = SyncOps.UPSERT,
        updatedAt = UtcTime.formatEpochSec(NOW), payload = Json.parseToJsonElement(payload) as JsonObject,
    )

    private suspend fun seed() {
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(
                pull(1, "m1", "mistake", """{"id":"m1","subject_id":1,"tag_ids":["ta"],"archived_at":null}"""),
                pull(2, "m2", "mistake", """{"id":"m2","subject_id":1,"tag_ids":[]}"""),
                pull(3, "ta", "tag", """{"id":"ta","user_id":"u1","name":"A","type":"CUSTOM"}"""),
            ),
        )
    }

    @Test
    fun archiveUploadsArchivedBoolAndStripsArchivedAt() = runBlocking {
        seed()
        val r = repo.batchMistakes(listOf("m1", "m1", "missing"), BatchAction.ARCHIVE)
        assertEquals(1, r.succeeded)
        assertEquals(1, r.failed)
        assertEquals(BatchItemStatus.NOT_FOUND, r.results.last().status)
        assertTrue(repo.mistakes().first { it.id == "m1" }.isArchived)
        val payload = store.pendingMutations(SyncScopes.USER_DATA, 10).single().payload!!
        assertTrue(payload["archived"]!!.jsonPrimitive.boolean)
        assertFalse("archived_at" in payload)

        // 幂等：再次归档无变化且不新增 archived 变更
        assertFalse(repo.batchMistakes(listOf("m1"), BatchAction.ARCHIVE).results.single().changed)
        repo.setMistakeArchived("m1", false)
        assertNull(repo.mistakes().first { it.id == "m1" }.archivedAt)
        val last = store.pendingMutations(SyncScopes.USER_DATA, 10).last().payload!!
        assertEquals(false, last["archived"]!!.jsonPrimitive.boolean)
    }

    @Test
    fun batchTagDeleteAndGuards() = runBlocking {
        seed()
        val add = repo.batchMistakes(listOf("m1", "m2"), BatchAction.ADD_TAG, "ta")
        assertEquals(listOf(false, true), add.results.map { it.changed })
        assertEquals(listOf("ta"), repo.mistakes().first { it.id == "m2" }.tagIds)
        repo.batchMistakes(listOf("m2"), BatchAction.REMOVE_TAG, "ta")
        assertTrue(repo.mistakes().first { it.id == "m2" }.tagIds.isEmpty())

        assertEquals("BATCH_TOO_LARGE", assertFailsWith<TagRuleException> {
            repo.batchMistakes((1..101).map { "x$it" }, BatchAction.ARCHIVE)
        }.code)
        assertEquals("TAG_NOT_FOUND", assertFailsWith<TagRuleException> {
            repo.batchMistakes(listOf("m1"), BatchAction.ADD_TAG, "nope")
        }.code)

        repo.batchMistakes(listOf("m2"), BatchAction.DELETE)
        assertEquals(listOf("m1"), repo.mistakes().map { it.id })
        assertTrue(store.pendingMutations(SyncScopes.USER_DATA, 20).any { it.op == SyncOps.DELETE && it.entityId == "m2" })
    }

    @Test
    fun perMistakeTagLimitIsItemLevelError() = runBlocking {
        val ten = (1..10).joinToString(",") { "\"t$it\"" }
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(
                pull(1, "m1", "mistake", """{"id":"m1","subject_id":1,"tag_ids":[$ten]}"""),
                pull(2, "new", "tag", """{"id":"new","user_id":"u1","name":"N","type":"CUSTOM"}"""),
            ),
        )
        val item = repo.batchMistakes(listOf("m1"), BatchAction.ADD_TAG, "new").results.single()
        assertEquals(BatchItemStatus.ERROR, item.status)
        assertEquals("TAG_LIMIT_PER_MISTAKE", item.code)
    }

    @Test
    fun deletingTagDetachesFromLocalMistakes() = runBlocking {
        seed()
        repo.deleteTag(repo.tags().first { it.id == "ta" })
        assertTrue(repo.mistakes().first { it.id == "m1" }.tagIds.isEmpty())
    }

    @Test
    fun deadLetterKeepsServerErrorCode() = runBlocking {
        seed()
        repo.createTag("X")
        val mutation = store.pendingMutations(SyncScopes.USER_DATA, 10).single()
        store.markFailed(SyncScopes.USER_DATA, mutation.mutationId, "TAG_NAME_DUPLICATE")
        val dead = repo.deadMutationDetails().single()
        assertEquals("tag", dead.entityType)
        assertEquals("TAG_NAME_DUPLICATE", dead.code)
        assertEquals(1L, repo.deadMutationCounts().values.sum())
    }

    @Test
    fun createTagEnforcesRules() = runBlocking {
        seed()
        assertEquals("TAG_NAME_DUPLICATE", assertFailsWith<TagRuleException> { repo.createTag("a") }.code)
        assertEquals("TAG_NAME_INVALID", assertFailsWith<TagRuleException> { repo.createTag("x".repeat(21)) }.code)
    }

    @Test
    fun archivedMistakesLeaveTodayQueueAndOverlayButKeepPlan() = runBlocking {
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(
                pull(1, "m1", "mistake", """{"id":"m1","subject_id":1,"kp_ids":[5],"mastery":"UNMASTERED"}"""),
                pull(2, "m2", "mistake", """{"id":"m2","subject_id":1,"kp_ids":[5],"mastery":"UNMASTERED"}"""),
            ),
        )
        val due = UtcTime.formatEpochSec(NOW)
        store.applyChanges(
            SyncScopes.REVIEW_DATA,
            listOf(
                pull(3, "p1", "review_plan", """{"id":"p1","mistake_id":"m1","next_review_at":"$due"}"""),
                pull(4, "p2", "review_plan", """{"id":"p2","mistake_id":"m2","next_review_at":"$due"}"""),
            ),
        )
        assertEquals(2, repo.todayQueue().items.size)
        assertEquals(2, repo.knowledgeOverlay()[5L]!!.mistakeCount)

        repo.setMistakeArchived("m1", true)
        assertEquals(listOf("m2"), repo.todayQueue().items.map { it.mistake!!.id })
        assertEquals(1, repo.knowledgeOverlay()[5L]!!.mistakeCount)

        // 归档期间仍可提交复习（历史记录），计划保留；取消归档后恢复入队
        store.recordLocalReview("p1", "m1", com.mathmistake.shared.review.Grade.REMEMBERED)
        repo.setMistakeArchived("m1", false)
        assertTrue(repo.todayQueue().items.size <= 2)
        assertEquals(2, repo.knowledgeOverlay()[5L]!!.mistakeCount)
    }

    private companion object {
        const val NOW = 1_800_000_000L
    }
}
