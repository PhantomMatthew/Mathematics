package com.exercitare.shared.repository

import com.exercitare.shared.auth.TokenStore
import com.exercitare.shared.db.SqlDelightLocalStore
import com.exercitare.shared.db.SyncDatabase
import com.exercitare.shared.db.createSyncDriver
import com.exercitare.shared.model.MistakeContent
import com.exercitare.shared.model.CreatePracticeSetRequest
import com.exercitare.shared.model.PullChange
import com.exercitare.shared.model.SyncOps
import com.exercitare.shared.model.SyncScopes
import com.exercitare.shared.model.TokenPair
import com.exercitare.shared.net.ApiClient
import com.exercitare.shared.review.Grade
import com.exercitare.shared.sync.LocalSyncStatus
import com.exercitare.shared.sync.SyncEngine
import com.exercitare.shared.sync.SyncScheduler
import com.exercitare.shared.time.UtcTime
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.MockRequestHandleScope
import io.ktor.client.engine.mock.respond
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpMethod
import io.ktor.http.HttpStatusCode
import io.ktor.http.content.OutgoingContent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/**
 * AppRepository 集成行为（内存 sqlite + MockEngine）：
 * - grade() 离线优先：本地即时落库 PENDING，防抖后由 SyncEngine 上行（§9.1/§9.2）
 * - captureMistake() 录入链路：STS 直传 → 本地 PENDING + mutation 入队 → 防抖上行（§5/§9.2）
 * - confirmOcr() 在线动作：POST /mistakes/{id}/confirm-ocr，成功后 syncNow 拉下行（§6.1）
 * - restoreSession() 启动登录态判定（对齐 iOS AppEnvironment.live）
 *
 * 注：ktor MockEngine 在被 launch 的协程中会切到真实线程，故用 runBlocking + 真实时间
 * 短防抖窗口（100ms），轮询等待异步同步完成；精确的 30s 防抖语义由 SyncSchedulerTest 覆盖。
 */
class AppRepositoryTest {

    private lateinit var driver: app.cash.sqldelight.db.SqlDriver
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
    fun gradeWritesLocallyThenDebouncedSyncPushesReviewLog() = runBlocking {
        seedMistakeAndPlan()
        var pushCalls = 0
        val engine = MockEngine { req ->
            when {
                req.url.encodedPath.endsWith("/sync/push") -> {
                    pushCalls++
                    val body = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
                    val results = Json.parseToJsonElement(body).jsonObject["mutations"]!!.jsonArray
                        .joinToString(",") { m ->
                            val o = m.jsonObject
                            """{"mutation_id":"${o["mutation_id"]!!.jsonPrimitive.content}","status":"applied",""" +
                                """"entity_id":"${o["entity_id"]!!.jsonPrimitive.content}","sync_seq":7}"""
                        }
                    jsonResp("""{"scope":"review_data","results":[$results]}""")
                }
                req.url.encodedPath.endsWith("/sync/pull") -> {
                    val scopeParam = req.url.parameters["scope"]!!
                    val cursor = req.url.parameters["cursor"] ?: req.url.parameters["version"] ?: "0"
                    jsonResp("""{"scope":"$scopeParam","changes":[],"next_cursor":$cursor,"has_more":false}""")
                }
                else -> respond("", HttpStatusCode.NoContent)
            }
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val errors = mutableListOf<Throwable>()
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 100, onError = { synchronized(errors) { errors += it } }),
            tokenStore, nowEpochSec = { NOW },
        )

        val next = repo.grade("p1", "m1", Grade.REMEMBERED)

        // 离线优先：本地即时生效（队列立即移除到期项），上行防抖未触发
        assertEquals(2.5, next.intervalDays)
        assertEquals(1, store.pendingMutations(SyncScopes.REVIEW_DATA, 10).size)
        assertEquals(0, repo.todayQueue().items.size, "评分后该 plan 不再到期（next_review_at = now + 2.5 天）")
        assertEquals(0, pushCalls, "防抖窗口内不应上行（§9.1）")

        // 防抖窗口后触发一轮上行，applied 后 mutation 出队
        awaitUntil { pushCalls == 1 }
        awaitUntil { store.pendingMutations(SyncScopes.REVIEW_DATA, 10).isEmpty() }
        assertEquals(emptyList(), synchronized(errors) { errors.toList() }.map { it.toString() })
    }

    @Test
    fun restoreSessionReturnsTokensAndSyncsWhenAccessValid() = runBlocking {
        tokenStore.tokens = TokenPair(
            accessToken = "a", accessTokenTtlS = 3600, refreshToken = "r",
            savedAtEpochSec = NOW - 100, // 有效期内
        )
        var pullCalls = 0
        val engine = MockEngine { req ->
            if (req.url.encodedPath.endsWith("/sync/pull")) {
                pullCalls++
                val scopeParam = req.url.parameters["scope"]!!
                jsonResp("""{"scope":"$scopeParam","changes":[],"next_cursor":0,"has_more":false}""")
            } else {
                respond("", HttpStatusCode.NoContent)
            }
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val errors = mutableListOf<Throwable>()
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, onError = { synchronized(errors) { errors += it } }),
            tokenStore, nowEpochSec = { NOW },
        )

        val tokens = repo.restoreSession()

        assertEquals("a", tokens?.accessToken, "access token 有效：恢复登录态")
        awaitUntil { pullCalls == SyncScopes.ALL.size }
        assertEquals(emptyList(), synchronized(errors) { errors.toList() }.map { it.toString() })
    }

    @Test
    fun restoreSessionReturnsNullWhenExpiredOrMissing() = runBlocking {
        var pullCalls = 0
        val engine = MockEngine { req ->
            if (req.url.encodedPath.endsWith("/sync/pull")) pullCalls++
            jsonResp("""{"scope":"catalog","changes":[],"next_cursor":0,"has_more":false}""")
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val repo = AppRepository(api, store, SyncScheduler(SyncEngine(api, store), scope = scope), tokenStore, nowEpochSec = { NOW })

        assertNull(repo.restoreSession(), "无 token：进登录页")

        tokenStore.tokens = TokenPair(
            accessToken = "a", accessTokenTtlS = 3600, refreshToken = "r",
            savedAtEpochSec = NOW - 7200, // 已过期（对齐 iOS：保守回登录页重新登录）
        )
        assertNull(repo.restoreSession(), "access token 过期：进登录页")

        // 确认无同步被触发
        assertNull(withTimeoutOrNull(500) { while (pullCalls == 0) delay(20); pullCalls }, "未恢复会话不应触发同步")
    }

    @Test
    fun restoreSessionRefreshesExpiredAccessTokenBeforeLogin() = runBlocking {
        tokenStore.tokens = TokenPair(
            accessToken = "old_access", accessTokenTtlS = 3600, refreshToken = "old_refresh",
            savedAtEpochSec = NOW - 7200, // access 已过期，但 refresh 仍有效
        )
        var pullCalls = 0
        val engine = MockEngine { req ->
            when {
                req.url.encodedPath.endsWith("/auth/refresh") -> jsonResp(
                    """{"access_token":"new_access","access_token_ttl_s":3600,""" +
                        """"refresh_token":"new_refresh","refresh_token_ttl_s":2592000}""",
                )
                req.url.encodedPath.endsWith("/sync/pull") -> {
                    pullCalls++
                    val scopeParam = req.url.parameters["scope"]!!
                    jsonResp("""{"scope":"$scopeParam","changes":[],"next_cursor":0,"has_more":false}""")
                }
                else -> respond("", HttpStatusCode.NoContent)
            }
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val repo = AppRepository(api, store, SyncScheduler(SyncEngine(api, store), scope = scope), tokenStore, nowEpochSec = { NOW })

        val tokens = repo.restoreSession()

        assertEquals("new_access", tokens?.accessToken, "access 过期：先 refresh 恢复会话，不直接跳登录页")
        assertEquals("new_refresh", tokenStore.tokens?.refreshToken, "refresh 轮换的新令牌对必须落库（§11）")
        awaitUntil { pullCalls == SyncScopes.ALL.size }
    }

    // ---------- 录入链路（ARCHITECTURE.md §5） ----------

    @Test
    fun emptyOrDeletedSubjectStopsUploadAndCreationWithoutMathFallback() = runBlocking {
        var requests = 0
        val api = ApiClient(
            baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore,
            engine = MockEngine { requests++; respond("", HttpStatusCode.NoContent) }, sleeper = {},
        )
        val scheduler = SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000)
        val repo = AppRepository(api, store, scheduler, tokenStore, nowEpochSec = { NOW })
        try {
            assertFailsWith<IllegalArgumentException> {
                repo.captureMistake(byteArrayOf(9), "jpg", 1, 3)
            }
            assertFailsWith<IllegalArgumentException> {
                repo.createMistake(1, MistakeContent(stemText = "题干", answer = "答案"), 3, emptyList(), emptyList())
            }
            assertFailsWith<IllegalArgumentException> {
                repo.createPracticeSet(CreatePracticeSetRequest(source = "SMART"))
            }
            store.applyChanges(SyncScopes.CATALOG, listOf(
                pullChange(1, "42", "subject", """{"id":42,"name":"英语","sort_order":0}"""),
                pullChange(2, "1", "subject", """{"id":1,"name":"数学","sort_order":1}"""),
                pullChange(3, "77", "knowledge_point", """{"id":77,"subject_id":42,"name":"语法"}"""),
            ))
            assertEquals(listOf(42, 1), repo.subjects().map { it.id })
            assertEquals(42, repo.createMistake(
                42, MistakeContent(stemText = "题干", answer = "答案"), 3, listOf(77), emptyList(),
            ).subjectId)
            assertEquals(1, repo.createMistake(
                1, MistakeContent(stemText = "题干", answer = "答案"), 3, emptyList(), emptyList(),
            ).subjectId)
            assertFailsWith<IllegalArgumentException> {
                repo.createMistake(1, MistakeContent(stemText = "题干", answer = "答案"), 3, listOf(77), emptyList())
            }
            store.applyChanges(SyncScopes.CATALOG, listOf(
                PullChange(syncSeq = 4, entityType = "subject", entityId = "42", op = SyncOps.DELETE),
            ))
            assertFailsWith<IllegalArgumentException> {
                repo.captureMistake(byteArrayOf(9), "jpg", 42, 3)
            }
            assertFailsWith<IllegalArgumentException> {
                repo.createPracticeSet(CreatePracticeSetRequest(source = "KP", kpId = 77))
            }
            assertEquals(0, requests)
            assertEquals(2, store.pendingMutations(SyncScopes.USER_DATA, 10).size)
        } finally {
            scheduler.stopAndJoin()
        }
    }

    @Test
    fun captureMistakeUploadsThenWritesLocalPendingAndDebouncedPush() = runBlocking {
        store.applyChanges(SyncScopes.CATALOG, listOf(
            pullChange(1, "1", "subject", """{"id":1,"name":"数学"}"""),
        ))
        val putUrls = mutableListOf<String>()
        var pushCalls = 0
        val engine = MockEngine { req ->
            when {
                req.url.encodedPath.endsWith("/uploads/sts") -> jsonResp(
                    """{"endpoint":"https://oss.test","bucket":"b","object_key":"u1/2026-10/cap.jpg",""" +
                        """"credential":{"method":"PUT","url":"https://oss.test/put/cap.jpg?sig=x"},""" +
                        """"expires_at":"2026-10-10T09:00:00Z"}""",
                )
                req.method == HttpMethod.Put -> {
                    putUrls += req.url.toString()
                    respond("", HttpStatusCode.OK)
                }
                req.url.encodedPath.endsWith("/sync/push") -> {
                    pushCalls++
                    val body = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
                    val results = Json.parseToJsonElement(body).jsonObject["mutations"]!!.jsonArray
                        .joinToString(",") { m ->
                            val o = m.jsonObject
                            """{"mutation_id":"${o["mutation_id"]!!.jsonPrimitive.content}","status":"applied",""" +
                                """"entity_id":"${o["entity_id"]!!.jsonPrimitive.content}","sync_seq":7}"""
                        }
                    jsonResp("""{"scope":"user_data","results":[$results]}""")
                }
                req.url.encodedPath.endsWith("/sync/pull") -> {
                    val scopeParam = req.url.parameters["scope"]!!
                    val cursor = req.url.parameters["cursor"] ?: req.url.parameters["version"] ?: "0"
                    jsonResp("""{"scope":"$scopeParam","changes":[],"next_cursor":$cursor,"has_more":false}""")
                }
                else -> respond("", HttpStatusCode.NoContent)
            }
        }
        // M4：STS 直传域 oss.test 显式进白名单（模拟服务端下发的对象存储域）
        val api = ApiClient(
            baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {},
            allowedUploadHosts = setOf("oss.test"),
        )
        val errors = mutableListOf<Throwable>()
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 100, onError = { synchronized(errors) { errors += it } }),
            tokenStore, nowEpochSec = { NOW },
        )

        // 在线链路：STS 凭证 → 预签名 PUT 直传 → 本地落库
        val m = repo.captureMistake(byteArrayOf(9, 9), fileExt = "jpg", subjectId = 1, difficulty = 2)

        assertEquals(listOf("https://oss.test/put/cap.jpg?sig=x"), putUrls, "应直传 STS 凭证给出的预签名 URL")
        assertEquals("NONE", m.ocrStatus)
        assertEquals(listOf("u1/2026-10/cap.jpg"), m.content.images)
        // 本地 mistakes PENDING + mutation 入队（payload 全量字段，§4.1）
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(SyncScopes.USER_DATA, m.id)?.status)
        val pending = store.pendingMutations(SyncScopes.USER_DATA, 10)
        assertEquals(1, pending.size)
        assertEquals("mistake", pending[0].entityType)
        assertEquals(SyncOps.CREATE, pending[0].op)
        val payload = pending[0].payload!!
        assertEquals(1, payload["subject_id"]!!.jsonPrimitive.int)
        assertEquals("capture", payload["source"]!!.jsonPrimitive.content)
        assertEquals(2, payload["difficulty"]!!.jsonPrimitive.int)
        assertEquals("u1/2026-10/cap.jpg", payload["content"]!!.jsonObject["images"]!!.jsonArray[0].jsonPrimitive.content)
        assertEquals("", payload["content"]!!.jsonObject["stem_text"]!!.jsonPrimitive.content)
        assertEquals(0, payload["kp_ids"]!!.jsonArray.size)
        assertEquals(0, payload["tag_ids"]!!.jsonArray.size)
        assertEquals(0, pushCalls, "防抖窗口内不应上行（§9.1）")

        // 防抖窗口后上行，applied 后出队并置 SYNCED
        awaitUntil { pushCalls == 1 }
        awaitUntil { store.pendingMutations(SyncScopes.USER_DATA, 10).isEmpty() }
        assertEquals(LocalSyncStatus.SYNCED, store.getEntity(SyncScopes.USER_DATA, m.id)?.status)
        assertEquals(emptyList(), synchronized(errors) { errors.toList() }.map { it.toString() })
    }

    @Test
    fun confirmOcrOnlineCallsApiThenTriggersSyncPull() = runBlocking {
        var confirmBody = ""
        var pullCalls = 0
        val engine = MockEngine { req ->
            when {
                req.url.encodedPath.endsWith("/confirm-ocr") -> {
                    confirmBody = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
                    jsonResp(
                        """{"id":"m1","subject_id":1,"ocr_status":"DONE","source":"capture","difficulty":2,""" +
                            """"content":{"stem_text":"修正后题干","images":["u1/2026-10/cap.jpg"]}}""",
                    )
                }
                req.url.encodedPath.endsWith("/sync/pull") -> {
                    pullCalls++
                    val scopeParam = req.url.parameters["scope"]!!
                    val cursor = req.url.parameters["cursor"] ?: req.url.parameters["version"] ?: "0"
                    jsonResp("""{"scope":"$scopeParam","changes":[],"next_cursor":$cursor,"has_more":false}""")
                }
                req.url.encodedPath.endsWith("/sync/push") -> jsonResp("""{"scope":"user_data","results":[]}""")
                else -> respond("", HttpStatusCode.NoContent)
            }
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val errors = mutableListOf<Throwable>()
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, onError = { synchronized(errors) { errors += it } }),
            tokenStore, nowEpochSec = { NOW },
        )

        val m = repo.confirmOcr("m1", MistakeContent(stemText = "修正后题干"), kpIds = listOf(7), accepted = true)

        assertEquals("m1", m.id)
        assertEquals("DONE", m.ocrStatus)
        val body = Json.parseToJsonElement(confirmBody).jsonObject
        assertEquals("修正后题干", body["content"]!!.jsonObject["stem_text"]!!.jsonPrimitive.content)
        assertEquals(listOf(7L), body["kp_ids"]!!.jsonArray.map { it.jsonPrimitive.long })
        assertEquals(true, body["accepted"]!!.jsonPrimitive.boolean)

        // 成功后触发一轮 syncNow 拉下行（OCR 回写 + 复习计划，§6.1）
        awaitUntil { pullCalls == SyncScopes.ALL.size }
        assertEquals(emptyList(), synchronized(errors) { errors.toList() }.map { it.toString() })
    }

    @Test
    fun confirmOcrDuplicateDiscardsCandidateAndRetainsExisting() = runBlocking {
        val engine = MockEngine { req ->
            when {
                req.url.encodedPath.endsWith("/confirm-ocr") -> jsonResp(
                    """{"id":"existing","subject_id":1,"ocr_status":"DONE","source":"MANUAL","difficulty":3,""" +
                        """"content":{"stem_text":"既有题干","answer":"42"}}""",
                )
                req.url.encodedPath.endsWith("/sync/pull") -> {
                    val scopeParam = req.url.parameters["scope"]!!
                    val cursor = req.url.parameters["cursor"] ?: req.url.parameters["version"] ?: "0"
                    jsonResp("""{"scope":"$scopeParam","changes":[],"next_cursor":$cursor,"has_more":false}""")
                }
                req.url.encodedPath.endsWith("/sync/push") -> jsonResp("""{"scope":"user_data","results":[]}""")
                else -> respond("", HttpStatusCode.NoContent)
            }
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000),
            tokenStore, nowEpochSec = { NOW },
        )
        store.createLocalMistake(
            subjectId = 1, difficulty = 3, objectKey = "", id = "existing",
            content = MistakeContent(stemText = "既有题干"), source = "MANUAL",
        )
        store.createLocalMistake(
            subjectId = 1, difficulty = 3, objectKey = "u1/candidate.jpg", id = "candidate",
        )

        val confirmed = repo.confirmOcr("candidate", MistakeContent(stemText = " 既有\n题干 "), emptyList(), accepted = true)

        assertEquals("existing", confirmed.id)
        assertEquals(listOf("existing"), store.fetchMistakes().map { it.id })
        assertEquals("既有题干", store.fetchMistakes().single().content.stemText)
        assertNull(store.pendingMutations(SyncScopes.USER_DATA, 10).firstOrNull { it.entityId == "candidate" })
    }

    // ---------- 标签（离线优先：本地 PENDING + mutation 入队，§9.2） ----------

    @Test
    fun tagCrudValidatesNameAndGuardsSystemTags() = runBlocking {
        val engine = MockEngine { respond("", HttpStatusCode.NoContent) }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000), // 长防抖：验证纯本地语义
            tokenStore, nowEpochSec = { NOW },
        )

        // 名称校验（对齐服务端 tags.name VARCHAR(30)）
        assertFailsWith<IllegalArgumentException> { repo.createTag("") }
        assertFailsWith<IllegalArgumentException> { repo.createTag("x".repeat(31)) }

        // 系统预置（user_id NULL）不可改/删
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(pullChange(1, "t-sys", entityType = "tag", payload = """{"id":"t-sys","user_id":null,"name":"粗心","type":"CAUSE"}""")),
        )
        val systemTag = repo.tags().single()
        assertEquals(true, systemTag.isSystem)
        assertFailsWith<IllegalArgumentException> { repo.renameTag(systemTag, "新名") }
        assertFailsWith<IllegalArgumentException> { repo.deleteTag(systemTag) }

        // 用户标签正常流转：create → rename → delete 各入队一条 mutation
        val tag = repo.createTag("期中复习")
        assertEquals(false, tag.isSystem)
        repo.renameTag(tag, "期末复习")
        assertEquals("期末复习", repo.tags().first { it.id == tag.id }.name)
        repo.deleteTag(tag.copy(name = "期末复习"))
        assertEquals(listOf("t-sys"), repo.tags().map { it.id })
        assertEquals(
            listOf(SyncOps.CREATE, SyncOps.UPDATE, SyncOps.DELETE),
            store.pendingMutations(SyncScopes.USER_DATA, 10).map { it.op },
        )
    }

    @Test
    fun setMistakeTagsReplacesTagIdsAndEnqueuesUpdateMutation() = runBlocking {
        val engine = MockEngine { respond("", HttpStatusCode.NoContent) }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000),
            tokenStore, nowEpochSec = { NOW },
        )
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(pullChange(3, "m1", entityType = "mistake", payload = """{"id":"m1","subject_id":1,"tag_ids":["t-old"]}""")),
        )

        val updated = repo.setMistakeTags("m1", listOf("t-a", "t-a", "t-b"))

        assertEquals(listOf("t-a", "t-b"), updated.tagIds, "tag_ids 全量替换并去重（§4.1）")
        val pending = store.pendingMutations(SyncScopes.USER_DATA, 10).single()
        assertEquals("mistake", pending.entityType)
        assertEquals(SyncOps.UPDATE, pending.op)
        assertEquals(
            listOf("t-a", "t-b"),
            pending.payload!!["tag_ids"]!!.jsonArray.map { it.jsonPrimitive.content },
        )
    }

    // ---------- 错题内容编辑（离线优先：本地全量回写 PENDING + update mutation 入队，§4.1/§9.2） ----------

    @Test
    fun updateMistakeContentWritesLocalAndEnqueuesUpdateMutationKeepingTagAndKpIds() = runBlocking {
        val engine = MockEngine { respond("", HttpStatusCode.NoContent) }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000), // 长防抖：验证纯本地语义
            tokenStore, nowEpochSec = { NOW },
        )
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(
                pullChange(
                    3, "m1", entityType = "mistake",
                    payload = """{"id":"m1","subject_id":1,"difficulty":2,""" +
                        """"content":{"stem_text":"旧题干","answer":"A"},"tag_ids":["t1"],"kp_ids":[7,9]}""",
                ),
            ),
        )

        val updated = repo.updateMistakeContent(
            "m1",
            MistakeContent(stemText = "新题干", answer = "B", analysis = "解析", myAnswer = "C"),
            difficulty = 4,
        )

        // 本地即时生效（本地库 SSOT）：内容/难度更新，tag_ids/kp_ids/subject_id 保持原值
        assertEquals("新题干", updated.content.stemText)
        assertEquals("B", updated.content.answer)
        assertEquals("解析", updated.content.analysis)
        assertEquals("C", updated.content.myAnswer)
        assertEquals(4, updated.difficulty)
        assertEquals(listOf("t1"), updated.tagIds, "内容编辑不丢 tag_ids")
        assertEquals(listOf(7L, 9L), updated.kpIds, "内容编辑不丢 kp_ids")
        assertEquals(1, updated.subjectId)
        assertEquals(LocalSyncStatus.PENDING, store.getEntity(SyncScopes.USER_DATA, "m1")?.status)

        // op=update mutation 入队，payload 全量字段且 tag_ids/kp_ids 不丢（§4.1）
        val pending = store.pendingMutations(SyncScopes.USER_DATA, 10).single()
        assertEquals("mistake", pending.entityType)
        assertEquals(SyncOps.UPDATE, pending.op)
        assertEquals(3L, pending.baseSeq, "base_seq 取本地已知的该实体 sync_seq")
        val payload = pending.payload!!
        assertEquals("新题干", payload["content"]!!.jsonObject["stem_text"]!!.jsonPrimitive.content)
        assertEquals(4, payload["difficulty"]!!.jsonPrimitive.int)
        assertEquals(listOf("t1"), payload["tag_ids"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals(listOf(7L, 9L), payload["kp_ids"]!!.jsonArray.map { it.jsonPrimitive.long })
    }

    @Test
    fun updateMistakeContentValidatesDifficultyAndExistingMistake() = runBlocking {
        val engine = MockEngine { respond("", HttpStatusCode.NoContent) }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = tokenStore, engine = engine, sleeper = {})
        val repo = AppRepository(
            api, store,
            SyncScheduler(SyncEngine(api, store), scope = scope, debounceMs = 60_000),
            tokenStore, nowEpochSec = { NOW },
        )
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(pullChange(1, "m1", "mistake", """{"id":"m1","content":{"stem_text":"题一"},"difficulty":3}""")),
        )

        // 难度越界（合法域 0-5，0 = 清除/未设置）
        assertFailsWith<IllegalArgumentException> { repo.updateMistakeContent("m1", MistakeContent(), 6) }
        assertFailsWith<IllegalArgumentException> { repo.updateMistakeContent("m1", MistakeContent(), -1) }
        // 错题不存在
        assertFailsWith<IllegalStateException> { repo.updateMistakeContent("m-gone", MistakeContent(), 3) }
        // 清除难度（0）合法
        assertEquals(0, repo.updateMistakeContent("m1", MistakeContent(stemText = "题一"), 0).difficulty)
        // 失败的调用不应入队 mutation（仅最后一次成功调用入队一条）
        assertEquals(1, store.pendingMutations(SyncScopes.USER_DATA, 10).size)
    }

    // ---------- 工具 ----------

    private suspend fun awaitUntil(condition: suspend () -> Boolean) {
        val ok = withTimeoutOrNull(5_000) {
            while (!condition()) delay(20)
            true
        }
        assertNotNull(ok, "等待异步同步完成超时")
    }

    private suspend fun seedMistakeAndPlan() {
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(pullChange(1, "m1", "mistake", """{"id":"m1","content":{"stem_text":"题一"}}""")),
        )
        store.applyChanges(
            SyncScopes.REVIEW_DATA,
            listOf(pullChange(2, "p1", "review_plan", """{"id":"p1","mistake_id":"m1","next_review_at":"${UtcTime.formatEpochSec(NOW)}"}""")),
        )
    }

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
