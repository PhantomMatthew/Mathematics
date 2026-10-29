package com.mathmistake.shared.net

import com.mathmistake.shared.auth.TokenStore
import com.mathmistake.shared.model.MistakeContent
import com.mathmistake.shared.model.SyncScopes
import com.mathmistake.shared.model.TokenPair
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.MockRequestHandleScope
import io.ktor.client.engine.mock.respond
import io.ktor.client.request.HttpRequestData
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpMethod
import io.ktor.http.HttpStatusCode
import io.ktor.http.content.OutgoingContent
import io.ktor.http.headersOf
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

private class InMemoryTokenStore(var tokens: TokenPair? = null) : TokenStore {
    override suspend fun load(): TokenPair? = tokens
    override suspend fun save(tokens: TokenPair) {
        this.tokens = tokens
    }
    override suspend fun clear() {
        tokens = null
    }
}

private val jsonHeaders = headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString())

private fun MockRequestHandleScope.jsonResp(
    body: String,
    status: HttpStatusCode = HttpStatusCode.OK,
    extra: List<Pair<String, String>> = emptyList(),
) = respond(body, status, io.ktor.http.Headers.build {
    append(HttpHeaders.ContentType, ContentType.Application.Json.toString())
    extra.forEach { (k, v) -> append(k, v) }
})

private const val USER_JSON = """{"id":"u1","phone":"138","nickname":"n","grade":3}"""

/**
 * ApiClient 协议行为单测（MockEngine）：
 * §12 429 Retry-After / 5xx 指数退避、401 刷新重试一次（轮换落库）、§5.3 catalog version+ETag。
 */
class ApiClientTest {

    @Test
    fun nudgeTooSoonSurfacesRetryAfterWithoutSleeping() = runTest {
        var calls = 0
        val engine = MockEngine {
            calls++
            jsonResp("""{"code":"NUDGE_TOO_SOON","message":"wait","retry_after_s":7200}""", HttpStatusCode.TooManyRequests,
                listOf(HttpHeaders.RetryAfter to "7200"))
        }
        val sleeps = mutableListOf<Long>()
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = { sleeps += it })

        val e = assertFailsWith<ApiHttpException> { api.nudgeAssignment("a1") }

        assertEquals(1, calls)
        assertTrue(sleeps.isEmpty())
        assertEquals(7200L, e.retryAfterS)
        assertEquals("NUDGE_TOO_SOON", e.code)
    }

    @Test
    fun patchAssignmentSendsExplicitNullToClearDue() = runTest {
        var body = ""
        val engine = MockEngine { req ->
            body = (req.body as io.ktor.http.content.OutgoingContent.ByteArrayContent).bytes().decodeToString()
            jsonResp("""{"id":"a1","reminder_offsets_hours":[]}""")
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

        val a = api.patchAssignment("a1", clearDueAt = true, reminderOffsetsHours = emptyList())

        assertEquals("""{"due_at":null,"reminder_offsets_hours":[]}""", body)
        assertEquals(emptyList(), a.reminderOffsetsHours)
    }

    @Test
    fun rateLimitedHonorsRetryAfter() = runTest {
        var calls = 0
        val engine = MockEngine {
            calls++
            if (calls == 1) {
                jsonResp("""{"code":"RATE_LIMITED","message":"slow down"}""", HttpStatusCode.TooManyRequests,
                    listOf(HttpHeaders.RetryAfter to "7"))
            } else {
                jsonResp("""{"items":[],"new_quota":0}""")
            }
        }
        val sleeps = mutableListOf<Long>()
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = { sleeps += it })

        val queue = api.todayQueue()

        assertEquals(2, calls)
        assertEquals(listOf(7_000L), sleeps, "429 应按 Retry-After 秒数退避（§12）")
        assertEquals(0, queue.items.size)
    }

    @Test
    fun serverErrorRetriesWithExponentialBackoffAndJitter() = runTest {
        var calls = 0
        val engine = MockEngine {
            calls++
            if (calls <= 2) jsonResp("""{"code":"","message":"boom"}""", HttpStatusCode.InternalServerError)
            else jsonResp("""{"items":[],"new_quota":0}""")
        }
        val sleeps = mutableListOf<Long>()
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = { sleeps += it })

        api.todayQueue()

        assertEquals(3, calls)
        assertEquals(2, sleeps.size)
        // §12：1s→2s 指数退避，抖动 ±20%
        assertTrue(sleeps[0] in 800..1_200, "首次退避应在 1s±20%：${sleeps[0]}")
        assertTrue(sleeps[1] in 1_600..2_400, "第二次退避应在 2s±20%：${sleeps[1]}")
    }

    @Test
    fun retriesExhaustedSurfacesApiException() = runTest {
        val engine = MockEngine { jsonResp("""{"code":"","message":"down"}""", HttpStatusCode.ServiceUnavailable) }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {}, maxRetries = 2)

        val e = assertFailsWith<ApiHttpException> { api.todayQueue() }
        assertEquals(503, e.status)
    }

    @Test
    fun unauthorizedRefreshesOnceAndPersistsRotatedTokens() = runTest {
        val store = InMemoryTokenStore(TokenPair(accessToken = "old_access", refreshToken = "old_refresh"))
        val seenAuth = mutableListOf<String?>()
        val engine = MockEngine { req ->
            if (req.url.encodedPath.endsWith("/auth/refresh")) {
                // 轮换语义：返回新令牌对，旧 refresh 立即作废
                jsonResp("""{"access_token":"new_access","refresh_token":"new_refresh"}""")
            } else {
                seenAuth += req.headers[HttpHeaders.Authorization]
                if (req.headers[HttpHeaders.Authorization] == "Bearer new_access") jsonResp(USER_JSON)
                else jsonResp("""{"code":"TOKEN_EXPIRED","message":"expired"}""", HttpStatusCode.Unauthorized)
            }
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = store, engine = engine, sleeper = {})

        val me = api.me()

        assertEquals("u1", me.id)
        assertEquals(listOf<String?>("Bearer old_access", "Bearer new_access"), seenAuth, "401 后应刷新并重试一次")
        assertEquals("new_access", store.tokens?.accessToken)
        assertEquals("new_refresh", store.tokens?.refreshToken, "新 refresh_token 必须落库（轮换语义）")
    }

    @Test
    fun refreshFailureClearsStoredTokensAndSurfaces401() = runTest {
        val store = InMemoryTokenStore(TokenPair(accessToken = "old_access", refreshToken = "old_refresh"))
        val engine = MockEngine { req ->
            if (req.url.encodedPath.endsWith("/auth/refresh")) {
                jsonResp("""{"code":"TOKEN_EXPIRED","message":"refresh revoked"}""", HttpStatusCode.Unauthorized)
            } else {
                jsonResp("""{"code":"TOKEN_EXPIRED","message":"expired"}""", HttpStatusCode.Unauthorized)
            }
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = store, engine = engine, sleeper = {})

        val e = assertFailsWith<ApiHttpException> { api.me() }
        assertEquals(401, e.status)
        assertNull(store.tokens, "refresh 失效（401）应清空本地令牌，回到登录态")
    }

    @Test
    fun catalogPullUsesVersionParamAndEtagCache() = runTest {
        val seen = mutableListOf<HttpRequestData>()
        val engine = MockEngine { req ->
            seen += req
            if (seen.size == 1) {
                jsonResp("""{"scope":"catalog","changes":[],"next_cursor":12,"has_more":false}""",
                    extra = listOf(HttpHeaders.ETag to "\"catalog-v12\""))
            } else {
                respond("", HttpStatusCode.NotModified, jsonHeaders)
            }
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

        val first = api.pull(SyncScopes.CATALOG, cursor = 0, limit = 500)
        assertEquals(12, first.nextCursor)

        val url1 = seen[0].url.toString()
        assertTrue("version=0" in url1, "catalog 游标参数应为 version=（§5.3）：$url1")
        assertTrue("cursor=" !in url1, "catalog 不应使用 cursor= 参数：$url1")

        val second = api.pull(SyncScopes.CATALOG, cursor = 12, limit = 500)
        assertEquals("\"catalog-v12\"", seen[1].headers[HttpHeaders.IfNoneMatch], "第二次请求应带 If-None-Match（§5.3）")
        assertEquals(12, second.nextCursor, "304 应保持游标不变")
        assertTrue(second.changes.isEmpty())
    }

    @Test
    fun nonCatalogPullUsesCursorParam() = runTest {
        var url = ""
        val engine = MockEngine { req ->
            url = req.url.toString()
            jsonResp("""{"scope":"user_data","changes":[],"next_cursor":0,"has_more":false}""")
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

        api.pull(SyncScopes.USER_DATA, cursor = 41, limit = 500)

        assertTrue("cursor=41" in url, "非 catalog 域应使用 cursor= 参数：$url")
        assertNotNull(url)
    }

    @Test
    fun goneMapsToCursorExpiredException() = runTest {
        val engine = MockEngine {
            jsonResp("""{"code":"CURSOR_EXPIRED","min_available_seq":88420}""", HttpStatusCode.Gone)
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

        val e = assertFailsWith<CursorExpiredException> { api.pull(SyncScopes.USER_DATA, cursor = 100, limit = 500) }
        assertEquals(88_420, e.minAvailableSeq)
    }

    // ========== uploads / OCR 确认（录入链路，ARCHITECTURE.md §5）==========

    @Test
    fun requestStsPostsPurposeAndDecodesSnakeCase() = runTest {
        var seenBody = ""
        val engine = MockEngine { req ->
            assertEquals("/uploads/sts", req.url.encodedPath)
            assertEquals(HttpMethod.Post, req.method)
            seenBody = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            jsonResp(
                """{"endpoint":"https://oss.example.com","bucket":"mistakes",""" +
                    """"object_key":"u1/2026-10/abc.jpg",""" +
                    """"credential":{"method":"PUT","url":"https://oss.example.com/mistakes/u1/2026-10/abc.jpg?sig=x"},""" +
                    """"expires_at":"2026-10-10T08:15:00Z"}""",
            )
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

        val sts = api.requestSts(purpose = "mistake_image", fileExt = "jpg")

        assertEquals("https://oss.example.com", sts.endpoint)
        assertEquals("mistakes", sts.bucket)
        assertEquals("u1/2026-10/abc.jpg", sts.objectKey, "object_key snake_case 解码")
        assertEquals("PUT", sts.credential.method)
        assertEquals("https://oss.example.com/mistakes/u1/2026-10/abc.jpg?sig=x", sts.credential.url)
        assertEquals("2026-10-10T08:15:00Z", sts.expiresAt, "expires_at snake_case 解码")
        val body = Json.parseToJsonElement(seenBody).jsonObject
        assertEquals("mistake_image", body["purpose"]!!.jsonPrimitive.content)
        assertEquals("jpg", body["file_ext"]!!.jsonPrimitive.content)
    }

    @Test
    fun uploadToStsPutsBytesToAbsoluteUrlWithBearerAndImageContentType() = runTest {
        val store = InMemoryTokenStore(TokenPair(accessToken = "acc", refreshToken = "ref"))
        var seen: HttpRequestData? = null
        var seenBytes: ByteArray? = null
        val engine = MockEngine { req ->
            seen = req
            seenBytes = (req.body as OutgoingContent.ByteArrayContent).bytes()
            respond("", HttpStatusCode.OK)
        }
        val api = ApiClient(
            baseUrl = "http://test",
            deviceId = "d1",
            tokenStore = store,
            engine = engine,
            sleeper = {},
            // M4：对象存储域须显式进白名单才允许附 Bearer（网关域 http://test 恒允许）
            allowedUploadHosts = setOf("oss.example.com"),
        )

        api.uploadToSts(
            "https://oss.example.com/mistakes/u1/2026-10/abc.jpg?sig=x",
            byteArrayOf(1, 2, 3),
            ContentType.Image.JPEG,
        )

        val req = seen!!
        assertEquals(HttpMethod.Put, req.method)
        assertEquals(
            "https://oss.example.com/mistakes/u1/2026-10/abc.jpg?sig=x",
            req.url.toString(),
            "预签名绝对 URL 原样使用（不经网关 baseUrl）",
        )
        assertEquals("Bearer acc", req.headers[HttpHeaders.Authorization])
        assertEquals("d1", req.headers["X-Device-Id"])
        assertEquals(ContentType.Image.JPEG.toString(), req.body.contentType?.toString())
        assertTrue(byteArrayOf(1, 2, 3).contentEquals(seenBytes!!), "二进制 body 原样上传")
    }

    @Test
    fun uploadToStsSkipsBearerForS3PresignedUrl() = runTest {
        val store = InMemoryTokenStore(TokenPair(accessToken = "acc", refreshToken = "ref"))
        var seen: HttpRequestData? = null
        val engine = MockEngine { req ->
            seen = req
            respond("", HttpStatusCode.OK)
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = store, engine = engine, sleeper = {})

        // MinIO/S3 对「Authorization 头 + query 签名」双鉴权直接拒绝，预签名 URL 必须免 Bearer
        api.uploadToSts(
            "http://minio.local:59000/mistakes-dev/u1/2026-10/abc.jpg?X-Amz-Signature=abc123&X-Amz-Expires=900",
            byteArrayOf(1),
            ContentType.Image.JPEG,
        )

        assertNull(seen!!.headers[HttpHeaders.Authorization], "预签名 URL 不应携带 Authorization 头")
    }

    @Test
    fun uploadToStsAttachesBearerToGatewayHostByDefault() = runTest {
        val store = InMemoryTokenStore(TokenPair(accessToken = "acc", refreshToken = "ref"))
        var seen: HttpRequestData? = null
        val engine = MockEngine { req ->
            seen = req
            respond("", HttpStatusCode.OK)
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = store, engine = engine, sleeper = {})

        // 网关域（baseUrl host）恒在白名单内，无需显式配置
        api.uploadToSts(
            "http://test:59000/mistakes-dev/u1/abc.jpg",
            byteArrayOf(1),
            ContentType.Image.JPEG,
        )

        assertEquals("Bearer acc", seen!!.headers[HttpHeaders.Authorization])
    }

    @Test
    fun uploadToStsRejectsNonWhitelistedHost() = runTest {
        val store = InMemoryTokenStore(TokenPair(accessToken = "acc", refreshToken = "ref"))
        var requests = 0
        val engine = MockEngine {
            requests++
            respond("", HttpStatusCode.OK)
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = store, engine = engine, sleeper = {})

        // M4：非预签名 URL 且 host 不在白名单 → 拒绝附 Bearer，请求不发出
        assertFailsWith<StsUploadHostNotAllowedException> {
            api.uploadToSts(
                "https://evil.example.com/mistakes/u1/abc.jpg",
                byteArrayOf(1),
                ContentType.Image.JPEG,
            )
        }
        assertEquals(0, requests, "拒绝时不应发出任何请求")
    }

    @Test
    fun confirmOcrPostsBodyAndDecodesMistake() = runTest {
        var seenPath = ""
        var seenBody = ""
        val engine = MockEngine { req ->
            seenPath = req.url.encodedPath
            seenBody = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            jsonResp(
                """{"id":"m1","subject_id":1,"ocr_status":"DONE","source":"capture","difficulty":2,""" +
                    """"content":{"stem_text":"1+1=?","images":["u1/2026-10/abc.jpg"]}}""",
            )
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

        val m = api.confirmOcr("m1", MistakeContent(stemText = "1+1=?"), kpIds = listOf(11, 22), accepted = true)

        assertEquals("/mistakes/m1/confirm-ocr", seenPath)
        val body = Json.parseToJsonElement(seenBody).jsonObject
        assertEquals("1+1=?", body["content"]!!.jsonObject["stem_text"]!!.jsonPrimitive.content)
        assertEquals(listOf(11L, 22L), body["kp_ids"]!!.jsonArray.map { it.jsonPrimitive.long })
        assertEquals(true, body["accepted"]!!.jsonPrimitive.boolean)
        assertEquals("m1", m.id)
        assertEquals("DONE", m.ocrStatus)
        assertEquals("1+1=?", m.content.stemText)
    }
}
