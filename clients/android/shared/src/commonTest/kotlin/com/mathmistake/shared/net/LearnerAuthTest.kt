package com.mathmistake.shared.net

import com.mathmistake.shared.auth.TokenStore
import com.mathmistake.shared.model.TokenPair
import io.ktor.client.engine.mock.*
import io.ktor.http.*
import io.ktor.http.content.OutgoingContent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import kotlin.test.*

class LearnerAuthTest {
    @Test fun publicPreviewAndAcceptanceUseExistingTokenStore() = runTest {
        var stored: TokenPair? = null
        val tokens = object: TokenStore {
            override suspend fun load() = stored
            override suspend fun save(tokens: TokenPair) { stored = tokens }
            override suspend fun clear() { stored = null }
        }
        val engine = MockEngine { request ->
            assertNull(request.headers[HttpHeaders.Authorization])
            assertEquals(ContentType.Application.Json,request.body.contentType)
            val body = Json.parseToJsonElement((request.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()).jsonObject
            val response = if (request.url.encodedPath.endsWith("/preview")) {
                assertEquals("one-use",body["code"]!!.jsonPrimitive.content)
                """{"child_id":"learner","requested_scopes":["read_summary"]}"""
            } else {
                assertEquals("/auth/learner/handoff/accept",request.url.encodedPath)
                assertEquals("11f11111-1111-4111-8111-111111111111",body["device_id"]!!.jsonPrimitive.content)
                assertEquals("a-private-password",body["password"]!!.jsonPrimitive.content)
                """{"access_token":"access","refresh_token":"refresh","access_token_ttl_s":1800,"refresh_token_ttl_s":3600}"""
            }
            respond(response,HttpStatusCode.OK,headersOf(HttpHeaders.ContentType,ContentType.Application.Json.toString()))
        }
        val api = ApiClient(baseUrl="http://test",deviceId="11f11111-1111-4111-8111-111111111111",tokenStore=tokens,engine=engine)
        assertEquals("learner",api.previewLearnerHandoff("one-use")["child_id"]!!.jsonPrimitive.content)
        assertNull(stored)
        api.learnerLogin(buildJsonObject {
            put("username","learner_one"); put("password","a-private-password"); put("code","one-use")
            put("confirmed",true); put("granted_scopes",JsonArray(listOf(JsonPrimitive("read_summary"))))
        })
        assertEquals("refresh",stored!!.refreshToken)
    }
}
