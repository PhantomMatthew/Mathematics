package com.exercitare.shared.ui

import java.io.File
import kotlin.test.*
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*

class LearningStoreTest {
    private fun withStore(test: suspend (File, (String) -> LearningStore) -> Unit) = runTest {
        val root = File(".learning-store-test-${java.util.UUID.randomUUID()}")
        try { test(root) { scope -> LearningStore(scope, FileLearningStorage(root)) } }
        finally { root.deleteRecursively() }
    }
    @Test fun reopenPreservesPayloadAndIsolatesAccounts() = withStore { _, open ->
        val first = open("api|alice")
        first.saveDraft("paper", buildJsonObject { put("answer", "draft") })
        val mutable = mutableMapOf<String, JsonElement>("id" to JsonPrimitive("stable"))
        val id = first.enqueue("paper", "/learning/papers", "POST", JsonObject(mutable))
        mutable["id"] = JsonPrimitive("changed-after-enqueue")
        assertEquals("stable", first.pending.single().body["id"]?.jsonPrimitive?.content)
        val reopened = open("api|alice")
        assertEquals(id, reopened.pending.single().id)
        assertEquals("draft", reopened.drafts["paper"]?.fields?.get("answer")?.jsonPrimitive?.content)
        assertTrue(open("api|bob").pending.isEmpty())
        assertTrue(open("other-api|alice").drafts.isEmpty())
        reopened.replay(sameAccount = { false }, send = { _, _, _ -> error("Cross-account replay") })
        assertEquals(1, reopened.pending.size)
    }
    @Test fun tutorRouteSurvivesReopenAndIsolatesAccountAndEnvironment() = withStore { _, open ->
        val first = open("api-a|alice")
        assertEquals("", first.tutorRouteID)
        first.saveTutorRouteID("glm")
        assertEquals("glm", open("api-a|alice").tutorRouteID)
        assertEquals("", open("api-a|bob").tutorRouteID)
        assertEquals("", open("api-b|alice").tutorRouteID)
        open("api-a|alice").saveTutorRouteID("")
        assertEquals("", open("api-a|alice").tutorRouteID)
    }
    @Test fun failuresBlockDependenciesAndNewerDraftSurvivesAcknowledgement() = withStore { _, open ->
        val store = open("api|alice")
        store.saveDraft("work", buildJsonObject { put("answer", "old") })
        val id = store.enqueue("work", "/learning/works", "POST", buildJsonObject { put("id", "one") })
        store.enqueue("feedback", "/learning/works/one/feedback", "POST", buildJsonObject { put("feedback_id", "two") })
        assertFailsWith<IllegalStateException> {
            store.replay(sameAccount = { true }, send = { _, _, _ -> error("offline") })
        }
        assertEquals("failed", store.pending.first().state)
        val reopened = open("api|alice")
        reopened.saveDraft("work", buildJsonObject { put("answer", "new") })
        reopened.retry(id)
        val paths = mutableListOf<String>()
        reopened.replay(sameAccount = { true }, send = { p, _, _ -> paths += p; JsonObject(emptyMap()) })
        assertEquals(listOf("/learning/works", "/learning/works/one/feedback"), paths)
        assertEquals("new", reopened.drafts["work"]?.fields?.get("answer")?.jsonPrimitive?.content)
        val conflict = reopened.enqueue("work", "/learning/papers/one", "PUT", buildJsonObject { put("base_updated_at", "old") })
        assertFailsWith<IllegalStateException> {
            reopened.replay(sameAccount = { true }, send = { _, _, _ -> error("HTTP 409") })
        }
        reopened.retry(conflict)
        assertEquals("conflict", reopened.pending.single().state)
    }
    @Test fun interruptedSendingRecoversStableMutation() = withStore { root, open ->
        val store = open("api|alice")
        val id = store.enqueue("work", "/learning/works", "POST", buildJsonObject { put("id", "stable") })
        val file = root.listFiles()!!.single()
        val state = Json.parseToJsonElement(file.readText()).jsonObject
        val pending = state["pending"]!!.jsonArray
        file.writeText(JsonObject(state + ("pending" to JsonArray(listOf(
            JsonObject(pending[0].jsonObject + ("state" to JsonPrimitive("sending"))),
        )))).toString())
        val reopened = open("api|alice")
        assertEquals("queued", reopened.pending.single().state)
        assertEquals(id, reopened.pending.single().id)
        reopened.replay(sameAccount = { true }, send = { _, _, body ->
            assertEquals("stable", body["id"]?.jsonPrimitive?.content); JsonObject(emptyMap())
        })
        assertTrue(open("api|alice").pending.isEmpty())
    }
    @Test fun automaticRetriesAreBoundedAndManualRetryKeepsPayload() = withStore { _, open ->
        val store = open("api|alice")
        val id = store.enqueue("work", "/learning/works", "POST", buildJsonObject { put("id", "stable") })
        var calls = 0
        repeat(5) {
            store.prepareAutomaticRetry()
            try { store.replay(sameAccount = { true }, send = { _, _, _ -> calls++; error("offline") }) }
            catch (_: IllegalStateException) { }
        }
        assertEquals(3, calls)
        assertEquals("failed", store.pending.single().state)
        store.retry(id)
        store.replay(sameAccount = { true }, send = { _, _, body ->
            assertEquals("stable", body["id"]?.jsonPrimitive?.content); JsonObject(emptyMap())
        })
        assertTrue(store.pending.isEmpty())
    }
}
