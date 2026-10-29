package com.mathmistake.shared.ui

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import kotlin.test.*

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class FamilyModelTest {
    @Test fun historyFollowsCursorPagesRatherThanTruncating() = runTest {
        val model = FamilyModel("env|parent", { "env|parent" }) { path, _, _ ->
            buildJsonObject {
                put("items", JsonArray(listOf(buildJsonObject { put("id", if (path.contains("cursor=")) "second" else "first") })))
                put("next_cursor", if (path.contains("cursor=")) "" else "next-page")
            }
        }
        assertEquals(listOf("first", "second"), model.collection("/family/audit").familyItems().map { it["id"].familyText() })
    }
    private fun child(id: String, permissions: Set<String> = emptySet()) = buildJsonObject {
        put("child_id", id); put("nickname", id)
        put("granted_scopes", JsonArray(permissions.map(::JsonPrimitive)))
    }
    @Test fun learnerNeedsPreviewAndActiveSubsetConsentWithoutParentEnrollment() = runTest {
        val calls = mutableListOf<String>()
        val model = FamilyModel("env|learner", { "env|learner" }) { path, method, _ ->
            calls += "$method $path"
            when {
                path == "/family/profile" -> buildJsonObject { put("enabled", false) }
                path.endsWith("/preview") -> buildJsonObject {
                    put("parent_name", "家长"); put("requested_scopes", JsonArray(listOf(JsonPrimitive("read_summary"))))
                }
                else -> buildJsonObject { put("items", JsonArray(emptyList())) }
            }
        }
        model.load()
        assertTrue(calls.none { it.contains("/children") })
        model.createChild("孩子", 3, true)
        assertNull(model.createInvitation(setOf("read_summary"), "parent"))
        assertTrue(calls.none { it.startsWith("POST") })
        model.accept(setOf("read_summary"), true)
        assertTrue(calls.none { it.endsWith("/accept") })
        model.previewCode("secret")
        model.accept(setOf("manage_plans"), true)
        model.accept(setOf("read_summary"), false)
        assertTrue(calls.none { it.endsWith("/accept") })
        model.accept(setOf("read_summary"), true)
        assertTrue(calls.indexOf("POST /family/invitations/preview") < calls.indexOf("POST /family/invitations/accept"))
        assertTrue(model.preview.isEmpty())
        assertTrue(model.pending.isEmpty())
    }
    @Test fun enablingNeedsExplicitDeclaration() = runTest {
        val bodies = mutableListOf<JsonObject?>()
        val model = FamilyModel("env|parent", { "env|parent" }) { _, method, body ->
            if (method == "PUT") bodies += body
            JsonObject(emptyMap())
        }
        model.enable("家长", false); assertTrue(bodies.isEmpty())
        model.enable("家长", true)
        assertEquals(JsonPrimitive(true), bodies.single()?.get("guardian_declaration"))
    }
    @Test fun failuresKeepFrozenPayloadAndStableUUIDForAllCreationKinds() = runTest {
        for (kind in listOf("child", "capture", "plan")) {
            val posts = mutableListOf<JsonObject?>()
            var failure = true
            val model = FamilyModel("env|parent", { "env|parent" }) { _, _, body ->
                posts += body
                if (failure) error("offline")
                JsonObject(emptyMap())
            }
            model.select(child("a", familyPermissions.keys))
            model.run { model.stableWrite(kind, "/family/test", buildJsonObject { put("name", "original") }) }
            assertTrue(model.locked(kind))
            failure = false
            model.run { model.stableWrite(kind, "/family/test", buildJsonObject { put("name", "changed") }) }
            assertEquals(posts[0], posts[1])
            assertTrue(Regex("[0-9a-f-]{36}").matches(posts[0]?.get("id").familyText()))
            assertFalse(model.locked(kind))
            failure = true
            model.run { model.stableWrite(kind, "/family/test", buildJsonObject { put("name", "second uncertain request") }) }
            val abandoned = posts.last()?.get("id")
            model.abandon(model.key(kind))
            failure = false
            model.run { model.stableWrite(kind, "/family/test", buildJsonObject { put("name", "changed after explicit abandonment") }) }
            assertNotEquals(abandoned, posts.last()?.get("id"))
            assertEquals(JsonPrimitive("changed after explicit abandonment"), posts.last()?.get("name"))
        }
    }
    @Test fun switchingChildClearsDataAndDiscardsLateResponse() = runTest {
        val response = CompletableDeferred<JsonObject>()
        val model = FamilyModel("env|parent", { "env|parent" }) { _, _, _ -> response.await() }
        model.profile = buildJsonObject { put("enabled", true) }
        model.select(child("a", setOf("read_summary")))
        val loading = launch { model.loadSummary() }
        runCurrent()
        model.select(child("b"))
        response.complete(buildJsonObject { put("count", 99) })
        loading.join()
        assertEquals("b", model.childId)
        assertTrue(model.summary.isEmpty())
        assertFalse(model.can("read_summary"))
    }
    @Test fun accountChangeDiscardsLateResponseAndDeniedCaptureNeverSends() = runTest {
        var identity = "env|parent"
        var count = 0
        val response = CompletableDeferred<JsonObject>()
        val model = FamilyModel(identity, { identity }) { _, _, _ -> count++; response.await() }
        model.profile = buildJsonObject { put("enabled", true) }
        model.select(child("a"))
        model.capture(buildJsonObject { put("source_mistake_id", "own") })
        assertEquals(0, count)
        model.select(child("a", setOf("read_summary")))
        val loading = launch { model.loadSummary() }
        runCurrent()
        identity = "other-env|parent"
        response.complete(buildJsonObject { put("count", 99) })
        loading.join()
        assertTrue(model.summary.isEmpty())
    }
    @Test fun independentParentCannotExpandSharingButChildCan() = runTest {
        val relation = buildJsonObject {
            put("parent_id", "parent"); put("child_id", "learner"); put("managed_child", false)
        }
        val parent = FamilyModel("env|parent", { "env|parent" }) { _, _, _ -> JsonObject(emptyMap()) }
        val learner = FamilyModel("env|learner", { "env|learner" }) { _, _, _ -> JsonObject(emptyMap()) }
        assertFalse(parent.mayEdit(relation)); assertTrue(learner.mayEdit(relation))
    }
    @Test fun sourceCopySendsOnlyOwnReferenceAndLabelsProvenance() = runTest {
        var sent: JsonObject? = null
        val model = FamilyModel("env|parent", { "env|parent" }) { _, _, body ->
            sent = body; JsonObject(emptyMap())
        }
        model.profile = buildJsonObject { put("enabled", true) }
        model.select(child("a", setOf("assist_capture")))
        model.capture(buildJsonObject { put("source_mistake_id", "own-question") })
        assertEquals(setOf("id", "source_mistake_id"), sent?.keys)
        assertTrue(model.notice.contains("PARENT_ASSISTED"))
        assertEquals(1, model.acknowledged["capture:a"])
    }
    @Test fun invalidInputsDoNotFreezeUnsendablePayload() = runTest {
        var count = 0
        val model = FamilyModel("env|parent", { "env|parent" }) { _, _, _ -> count++; JsonObject(emptyMap()) }
        model.profile = buildJsonObject { put("enabled", true) }
        model.select(child("a", setOf("manage_plans", "assist_capture")))
        model.createPlan(buildJsonObject { put("name", ""); put("exam_date", "bad"); put("minutes_per_day", 0) })
        model.capture(buildJsonObject { put("subject_id", 0); put("content", buildJsonObject { put("stem_text", "") }) })
        assertEquals(0, count)
        assertTrue(model.pending.isEmpty())
    }
}
