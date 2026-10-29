package com.mathmistake.shared.repository

import app.cash.sqldelight.db.SqlDriver
import com.mathmistake.shared.auth.TokenStore
import com.mathmistake.shared.db.SqlDelightLocalStore
import com.mathmistake.shared.db.SyncDatabase
import com.mathmistake.shared.db.createSyncDriver
import com.mathmistake.shared.model.PullChange
import com.mathmistake.shared.model.SyncOps
import com.mathmistake.shared.model.SyncScopes
import com.mathmistake.shared.model.TokenPair
import com.mathmistake.shared.net.ApiClient
import com.mathmistake.shared.net.InMemoryETagStore
import com.mathmistake.shared.review.Grade
import com.mathmistake.shared.sync.SyncEngine
import com.mathmistake.shared.sync.SyncScheduler
import com.mathmistake.shared.time.UtcTime
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.MockRequestHandleScope
import io.ktor.client.engine.mock.respond
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import java.io.IOException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import io.ktor.http.HttpMethod
import kotlinx.coroutines.CancellationException

/**
 * 登出清场回归（换账号防串数据）：
 * - logout 清 token + 全部 scope 本地库/上行队列/游标 + 冲突快照 + catalog ETag
 * - 尽力清理：服务端不可达（吊销失败）时本地清场照常完成
 * - 换号登录（新 token）后拉不到旧数据，旧账号 PENDING mutation 不带新 token 上行
 */
class LogoutCleanupTest {

    private lateinit var driver: SqlDriver
    private lateinit var store: SqlDelightLocalStore
    private val tokenStore = InMemoryTokenStore()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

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
    fun deleteAccountPreservesSessionOnServerFailureOrCancellationAndCleansOnRetry() = runBlocking {
        var outcome = "failure"
        var deletionCalls = 0
        val engine = MockEngine { req ->
            assertEquals("/users/me", req.url.encodedPath)
            assertEquals(HttpMethod.Delete, req.method)
            assertEquals("Bearer a", req.headers[HttpHeaders.Authorization])
            deletionCalls++
            when (outcome) {
                "failure" -> respond(
                    """{"code":"UNAVAILABLE","message":"retry"}""",
                    HttpStatusCode.ServiceUnavailable,
                    io.ktor.http.headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString()),
                )
                "cancel" -> throw CancellationException("cancelled")
                "unauthorized" -> respond("", HttpStatusCode.Unauthorized)
                else -> respond("", HttpStatusCode.NoContent)
            }
        }
        val etagStore = InMemoryETagStore()
        val api = ApiClient(
            baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore,
            engine = engine, sleeper = {}, etagStore = etagStore,
        )
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000),
            tokenStore, nowEpochSec = { NOW },
        )
        tokenStore.tokens = TokenPair(
            accessToken = "a", accessTokenTtlS = 3600, refreshToken = "r", savedAtEpochSec = NOW,
        )
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(pullChange(1, "m1", "mistake", """{"id":"m1","content":{"stem_text":"题一"}}""")),
        )
        store.setCursor(SyncScopes.USER_DATA, 7)
        repo.createTag("pending")
        assertFailsWith<Exception> { repo.deleteAccount() }
        assertNotNull(tokenStore.load())
        assertTrue(store.fetchMistakes().isNotEmpty())
        assertTrue(store.pendingMutations(SyncScopes.USER_DATA, 100).isNotEmpty())
        assertEquals(7, store.getCursor(SyncScopes.USER_DATA))
        outcome = "cancel"
        assertFailsWith<CancellationException> { repo.deleteAccount() }
        assertNotNull(tokenStore.load())
        assertTrue(store.fetchMistakes().isNotEmpty())
        outcome = "unauthorized"
        assertFailsWith<Exception> { repo.deleteAccount() }
        assertNotNull(tokenStore.load())
        assertTrue(store.fetchMistakes().isNotEmpty())
        outcome = "success"
        repo.deleteAccount()
        assertNull(tokenStore.load())
        assertTrue(store.fetchMistakes().isEmpty())
        assertTrue(store.pendingMutations(SyncScopes.USER_DATA, 100).isEmpty())
        assertEquals(0, store.getCursor(SyncScopes.USER_DATA))
        assertEquals(4, deletionCalls)
    }

    @Test
    fun logoutClearsLocalDataMutationsSnapshotsCursorsEtagAndToken() = runBlocking {
        var logoutCalls = 0
        var pushCalls = 0
        var pushTokenCleanupCalls = 0
        val engine = MockEngine { req ->
            when {
                req.url.encodedPath.endsWith("/auth/logout") -> {
                    logoutCalls++
                    respond("", HttpStatusCode.NoContent)
                }
                req.url.encodedPath.endsWith("/notifications/push-token") -> {
                    pushTokenCleanupCalls++
                    respond("", HttpStatusCode.NoContent)
                }
                req.url.encodedPath.endsWith("/sync/push") -> {
                    pushCalls++
                    jsonResp("""{"scope":"user_data","results":[]}""")
                }
                req.url.encodedPath.endsWith("/sync/pull") -> {
                    val scopeParam = req.url.parameters["scope"]!!
                    jsonResp("""{"scope":"$scopeParam","changes":[],"next_cursor":0,"has_more":false}""")
                }
                else -> respond("", HttpStatusCode.NoContent)
            }
        }
        val etagStore = InMemoryETagStore()
        val api = ApiClient(
            baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore,
            engine = engine, sleeper = {}, etagStore = etagStore,
        )
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000),
            tokenStore, nowEpochSec = { NOW },
            beforeLogout = { api.unregisterPushToken("d1", "android") },
        )

        // 登录态：有效 token + 本地数据 + PENDING mutation + 冲突快照 + 游标 + ETag
        tokenStore.tokens = TokenPair(
            accessToken = "a", accessTokenTtlS = 3600, refreshToken = "r", savedAtEpochSec = NOW,
        )
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(pullChange(1, "m1", "mistake", """{"id":"m1","subject_id":1,"content":{"stem_text":"题一"}}""")),
        )
        store.applyChanges(
            SyncScopes.REVIEW_DATA,
            listOf(pullChange(2, "p1", "review_plan", """{"id":"p1","mistake_id":"m1","next_review_at":"${UtcTime.formatEpochSec(NOW)}"}""")),
        )
        store.applyChanges(
            SyncScopes.CATALOG,
            listOf(pullChange(3, "1", "subject", """{"id":1,"name":"数学"}""")),
        )
        repo.createTag("期中复习") // PENDING + mutation 入队
        store.recordLocalReview("p1", "m1", Grade.REMEMBERED) // review_logs PENDING + mutation 入队
        store.applyConflict(
            scope = SyncScopes.USER_DATA,
            entityType = "mistake",
            entityId = "m1",
            localPayload = Json.parseToJsonElement("""{"id":"m1","content":{"stem_text":"旧版"}}""") as JsonObject,
            serverVersion = Json.parseToJsonElement("""{"id":"m1","content":{"stem_text":"服务端版"}}""") as JsonObject,
            syncSeq = 9,
        )
        for (s in SyncScopes.ALL) store.setCursor(s, 42)
        etagStore.saveCatalogEtag("\"catalog-v42\"")

        assertEquals(1, store.pendingMutations(SyncScopes.USER_DATA, 10).size)
        assertEquals(1, store.pendingMutations(SyncScopes.REVIEW_DATA, 10).size)
        assertEquals(1, store.snapshots(SyncScopes.USER_DATA, "m1").size)

        repo.logout()

        assertEquals(1, pushTokenCleanupCalls, "吊销登录态前应注销推送令牌")
        assertEquals(1, logoutCalls, "应尽力在线吊销 refresh_token")
        assertNull(tokenStore.load(), "本地令牌应清空")
        assertTrue(store.fetchMistakes().isEmpty(), "错题表应清空")
        assertTrue(store.fetchTags().isEmpty(), "标签表应清空")
        assertTrue(store.fetchSubjects().isEmpty(), "catalog 表应清空")
        assertTrue(repo.mistakes().isEmpty())
        assertTrue(repo.todayQueue().items.isEmpty(), "今日队列应为空（review_plans 已清）")
        for (s in SyncScopes.ALL) {
            assertTrue(store.pendingMutations(s, 10).isEmpty(), "$s 上行队列应清空")
            assertEquals(0, store.getCursor(s), "$s 游标应归零")
        }
        assertTrue(store.snapshots(SyncScopes.USER_DATA, "m1").isEmpty(), "冲突快照应清空")
        assertNull(etagStore.loadCatalogEtag(), "catalog ETag 应清除")

        // 换号登录（新 token）：同步一轮后本地仍无旧数据，旧 PENDING 不带新 token 上行
        tokenStore.tokens = TokenPair(
            accessToken = "b", accessTokenTtlS = 3600, refreshToken = "r2", savedAtEpochSec = NOW,
        )
        SyncEngine(api, store).syncAll()
        assertEquals(0, pushCalls, "登出已清上行队列，新账号不得推出旧账号 mutation")
        assertTrue(repo.mistakes().isEmpty(), "新账号拉不到旧错题")
        assertTrue(repo.tags().isEmpty(), "新账号拉不到旧标签")
    }

    @Test
    fun logoutBestEffortClearsLocalDataWhenServerUnreachable() = runBlocking {
        val engine = MockEngine { req ->
            if (req.url.encodedPath.endsWith("/auth/logout")) throw IOException("offline")
            respond("", HttpStatusCode.NoContent)
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000),
            tokenStore, nowEpochSec = { NOW },
        )
        tokenStore.tokens = TokenPair(
            accessToken = "a", accessTokenTtlS = 3600, refreshToken = "r", savedAtEpochSec = NOW,
        )
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(pullChange(1, "m1", "mistake", """{"id":"m1","content":{"stem_text":"题一"}}""")),
        )
        store.setCursor(SyncScopes.USER_DATA, 7)

        repo.logout() // 吊销失败不应中断本地清场

        assertNull(tokenStore.load(), "离线登出也应清本地令牌")
        assertTrue(store.fetchMistakes().isEmpty(), "离线登出也应清本地库")
        assertEquals(0, store.getCursor(SyncScopes.USER_DATA), "离线登出游标也应归零")
    }

    // ---------- 工具 ----------

    private fun pullChange(seq: Long, id: String, entityType: String, payload: String) = PullChange(
        syncSeq = seq,
        entityType = entityType,
        entityId = id,
        op = SyncOps.UPSERT,
        updatedAt = UtcTime.formatEpochSec(NOW),
        payload = Json.parseToJsonElement(payload) as JsonObject,
    )

    private fun MockRequestHandleScope.jsonResp(body: String) = respond(
        body, HttpStatusCode.OK,
        io.ktor.http.headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString()),
    )

    private class InMemoryTokenStore(var tokens: TokenPair? = null) : TokenStore {
        override suspend fun load(): TokenPair? = tokens
        override suspend fun save(tokens: TokenPair) {
            this.tokens = tokens
        }
        override suspend fun clear() {
            tokens = null
        }
    }

    private companion object {
        const val NOW = 1_800_000_000L
    }
}
