package com.mathmistake.shared.net

import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.*
import io.ktor.http.content.OutgoingContent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import kotlin.test.*

class NotebookApiTest {
    @Test fun analyticsDeletionSendsExplicitEmptyBodyWithoutRetry() = runTest {
        var calls = 0
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", sleeper = {}, engine = MockEngine { request ->
            calls++
            assertEquals("/learning/analytics/data", request.url.encodedPath)
            assertEquals(HttpMethod.Delete, request.method)
            val body = (request.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            assertEquals(JsonObject(emptyMap()), Json.parseToJsonElement(body))
            respond("""{"code":"UNAVAILABLE","message":"retry"}""", HttpStatusCode.ServiceUnavailable,
                headersOf(HttpHeaders.ContentType, "application/json"))
        })
        assertFailsWith<ApiHttpException> {
            api.notebookRequest("/learning/analytics/data", "DELETE", JsonObject(emptyMap()))
        }
        assertEquals(1, calls)
    }
    @OptIn(kotlin.io.encoding.ExperimentalEncodingApi::class)
    @Test fun scopedReplayRejectsReplacementAccountBeforeHttp() = runTest {
        val bob = "22f22222-2222-4222-8222-222222222222"
        val payload = kotlin.io.encoding.Base64.UrlSafe.encode("""{"sub":"$bob"}""".encodeToByteArray()).trimEnd('=')
        val tokens = com.mathmistake.shared.model.TokenPair(accessToken = "header.$payload.signature", refreshToken = "refresh")
        val store = object : com.mathmistake.shared.auth.TokenStore {
            override suspend fun load() = tokens
            override suspend fun save(tokens: com.mathmistake.shared.model.TokenPair) {}
            override suspend fun clear() {}
        }
        var calls = 0
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", tokenStore = store, engine = MockEngine {
            calls++; respond("{}", HttpStatusCode.OK, headersOf(HttpHeaders.ContentType, "application/json"))
        })
        assertFailsWith<IllegalStateException> {
            api.notebookRequest("/learning/works", "POST", JsonObject(emptyMap()), "http://test|11f11111-1111-4111-8111-111111111111")
        }
        assertEquals(0, calls)
        api.notebookRequest("/learning/works", "POST", JsonObject(emptyMap()), "http://test|$bob")
        assertEquals(1, calls)
    }
    @Test fun failedOnlineSubmitDoesNotAutoRetryAndPreservesExplicitNull() = runTest {
        var calls = 0
        val payload = buildJsonObject { put("id", "stable-id"); put("is_correct", JsonNull); put("answer", "draft") }
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", sleeper = {}, engine = MockEngine { request ->
            calls++
            assertEquals("/mistakes/m1/attempts", request.url.encodedPath)
            assertEquals(HttpMethod.Post, request.method)
            val body = (request.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            assertEquals(payload, Json.parseToJsonElement(body))
            respond("""{"code":"UNAVAILABLE","message":"retry"}""", HttpStatusCode.ServiceUnavailable,
                headersOf(HttpHeaders.ContentType, "application/json"))
        })
        repeat(2) { assertFailsWith<ApiHttpException> { api.notebookRequest("/mistakes/m1/attempts", "POST", payload) } }
        assertEquals(2, calls)
    }
    @Test fun emptyMembershipAndReportQuery() = runTest {
        val api = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = MockEngine { request ->
            if (request.method == HttpMethod.Delete) respond("", HttpStatusCode.NoContent)
            else {
                assertEquals("30", request.url.parameters["days"])
                respond("""{"mastery_evidence":"self_reported"}""", HttpStatusCode.OK, headersOf(HttpHeaders.ContentType, "application/json"))
            }
        })
        assertEquals(JsonObject(emptyMap()), api.notebookRequest("/notebooks/n1/mistakes/m1", "DELETE"))
        assertEquals("self_reported", api.notebookRequest("/study/report?days=30")["mastery_evidence"]!!.jsonPrimitive.content)
    }
}
