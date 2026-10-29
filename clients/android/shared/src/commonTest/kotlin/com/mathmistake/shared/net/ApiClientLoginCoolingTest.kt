package com.mathmistake.shared.net

import com.mathmistake.shared.auth.TokenStore
import com.mathmistake.shared.model.TokenPair
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.MockRequestHandleScope
import io.ktor.client.engine.mock.respond
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.http.content.OutgoingContent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

private class LoginCoolingTokenStore(var tokens: TokenPair? = null) : TokenStore {
    override suspend fun load(): TokenPair? = tokens
    override suspend fun save(tokens: TokenPair) {
        this.tokens = tokens
    }
    override suspend fun clear() {
        tokens = null
    }
}

private fun MockRequestHandleScope.coolingJsonResp(body: String, status: HttpStatusCode = HttpStatusCode.OK) =
    respond(body, status, io.ktor.http.headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString()))

/**
 * 注销冷静期恢复登录单测（MockEngine）：
 * 409 + ACCOUNT_COOLING 扁平包络 → AccountCoolingException（message 原文、验证码未消费可重试）；
 * confirm_restore 请求体透传；确认恢复后同一验证码重试成功。
 */
class ApiClientLoginCoolingTest {

    @Test
    fun coolingConflictMapsToAccountCoolingException() = runTest {
        var seenBody = ""
        val engine = MockEngine { req ->
            seenBody = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            coolingJsonResp(
                """{"code":"ACCOUNT_COOLING","message":"账号在注销冷静期（剩余 12 天），确认后恢复","request_id":"r1"}""",
                HttpStatusCode.Conflict,
            )
        }
        val store = LoginCoolingTokenStore()
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = store, engine = engine, sleeper = {})

        val e = assertFailsWith<AccountCoolingException> { api.login("13800000000", "123456") }

        assertEquals("账号在注销冷静期（剩余 12 天），确认后恢复", e.message, "message 原文携带供弹窗展示")
        assertEquals(null, store.tokens, "冷静期 409 不应落库令牌")
        val body = Json.parseToJsonElement(seenBody).jsonObject
        assertEquals("13800000000", body["phone"]!!.jsonPrimitive.content)
        assertEquals("123456", body["code"]!!.jsonPrimitive.content)
        assertEquals(false, body["confirm_restore"]!!.jsonPrimitive.boolean, "缺省 confirm_restore=false")
    }

    @Test
    fun nonCoolingConflictStaysApiHttpException() = runTest {
        val engine = MockEngine {
            coolingJsonResp("""{"code":"CODE_CONFLICT","message":"other"}""", HttpStatusCode.Conflict)
        }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

        val e = assertFailsWith<ApiHttpException> { api.login("13800000000", "123456") }
        assertEquals(409, e.status)
        assertEquals("CODE_CONFLICT", e.code)
    }

    @Test
    fun confirmRestoreRetriesSameCodeAndSavesTokens() = runTest {
        val seenBodies = mutableListOf<String>()
        val engine = MockEngine { req ->
            seenBodies += (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            if (seenBodies.size == 1) {
                coolingJsonResp(
                    """{"code":"ACCOUNT_COOLING","message":"账号在注销冷静期（剩余 3 天）","request_id":"r1"}""",
                    HttpStatusCode.Conflict,
                )
            } else {
                coolingJsonResp("""{"access_token":"acc","refresh_token":"ref"}""")
            }
        }
        val store = LoginCoolingTokenStore()
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = store, engine = engine, sleeper = {})

        assertFailsWith<AccountCoolingException> { api.login("13800000000", "123456") }
        // 确认恢复：同一验证码立即重试（409 未消费验证码）
        val tokens = api.login("13800000000", "123456", confirmRestore = true)

        assertEquals("acc", tokens.accessToken)
        assertEquals("acc", store.tokens?.accessToken, "恢复成功后令牌落库")
        assertEquals(2, seenBodies.size)
        val first = Json.parseToJsonElement(seenBodies[0]).jsonObject
        val second = Json.parseToJsonElement(seenBodies[1]).jsonObject
        assertEquals(false, first["confirm_restore"]!!.jsonPrimitive.boolean)
        assertEquals(true, second["confirm_restore"]!!.jsonPrimitive.boolean, "确认恢复透传 confirm_restore=true")
        assertEquals(first["phone"]!!.jsonPrimitive.content, second["phone"]!!.jsonPrimitive.content)
        assertEquals(first["code"]!!.jsonPrimitive.content, second["code"]!!.jsonPrimitive.content, "同一验证码原样重试")
    }
}
