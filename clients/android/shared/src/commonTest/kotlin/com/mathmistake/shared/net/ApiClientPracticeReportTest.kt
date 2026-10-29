package com.mathmistake.shared.net

import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.HttpStatusCode
import io.ktor.http.content.OutgoingContent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class ApiClientPracticeReportTest {
    private fun api(engine: MockEngine) =
        ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

    @Test
    fun reportSendsCategoriesAndReasonAndAcceptsNoContent() = runTest {
        var seenMethod = ""
        var seenPath = ""
        var seenBody = ""
        val engine = MockEngine { request ->
            seenMethod = request.method.value
            seenPath = request.url.encodedPath
            seenBody = (request.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            respond("", HttpStatusCode.NoContent)
        }

        api(engine).reportPracticeProblem(
            "problem-1",
            reason = "参考答案错误",
            categories = listOf("WRONG_ANSWER", "BAD_STEM"),
        )

        assertEquals("POST", seenMethod)
        assertEquals("/practice/problems/problem-1/report", seenPath)
        val body = Json.parseToJsonElement(seenBody).jsonObject
        assertEquals("参考答案错误", body["reason"]!!.jsonPrimitive.content)
        assertEquals(
            listOf("WRONG_ANSWER", "BAD_STEM"),
            body["categories"]!!.jsonArray.map { it.jsonPrimitive.content },
        )
    }

    @Test
    fun reportDoesNotRetryServerFailureOrSendInvalidInput() = runTest {
        var calls = 0
        val engine = MockEngine {
            calls += 1
            respond("""{"message":"failed"}""", HttpStatusCode.InternalServerError)
        }
        val client = api(engine)

        assertFailsWith<ApiHttpException> { client.reportPracticeProblem("problem-1") }
        assertEquals(1, calls)
        assertFailsWith<IllegalArgumentException> { client.reportPracticeProblem("problem-1", categories = emptyList()) }
        assertFailsWith<IllegalArgumentException> {
            client.reportPracticeProblem("problem-1", categories = listOf("UNKNOWN"))
        }
        assertFailsWith<IllegalArgumentException> { client.reportPracticeProblem("problem-1", reason = "x".repeat(501)) }
        assertFailsWith<IllegalArgumentException> { client.reportPracticeProblem("") }
        assertEquals(1, calls)
    }
}
