package com.mathmistake.shared.net

import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.HttpStatusCode
import io.ktor.http.content.OutgoingContent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class ApiClientPushTokenTest {
    private fun api(engine: MockEngine) =
        ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

    @Test
    fun registerSendsPutBodyAndAcceptsNoContent() = runTest {
        var seenMethod = ""
        var seenPath = ""
        var seenBody = ""
        val engine = MockEngine { request ->
            seenMethod = request.method.value
            seenPath = request.url.encodedPath
            seenBody = (request.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            respond("", HttpStatusCode.NoContent)
        }

        api(engine).registerPushToken("device-1", "android", "fcm-token")

        assertEquals("PUT", seenMethod)
        assertEquals("/notifications/push-token", seenPath)
        val body = Json.parseToJsonElement(seenBody).jsonObject
        assertEquals("device-1", body["device_id"]!!.jsonPrimitive.content)
        assertEquals("android", body["platform"]!!.jsonPrimitive.content)
        assertEquals("fcm-token", body["token"]!!.jsonPrimitive.content)
    }

    @Test
    fun unregisterSendsDeleteQueryAndRejectsInvalidInput() = runTest {
        var calls = 0
        var seenUrl = ""
        val engine = MockEngine { request ->
            calls += 1
            seenUrl = request.url.toString()
            respond("", HttpStatusCode.NoContent)
        }
        val client = api(engine)

        client.unregisterPushToken("device-1", "android")

        assertTrue("device_id=device-1" in seenUrl)
        assertTrue("platform=android" in seenUrl)
        assertFailsWith<IllegalArgumentException> { client.registerPushToken("", "android", "token") }
        assertFailsWith<IllegalArgumentException> { client.registerPushToken("device-1", "desktop", "token") }
        assertFailsWith<IllegalArgumentException> { client.registerPushToken("device-1", "android", "") }
        assertEquals(1, calls)
    }
}
