package com.mathmistake.shared.ui

import java.io.File
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import kotlin.test.*

class FamilyDraftDiskTest {
    @Test fun selfCredentialChangeIsScopedOnlineOnlyAndNeverDraftsSecrets() = runTest {
        val directory = File(".family-credentials-test-${java.util.UUID.randomUUID()}")
        try {
            var identity = "api|learner"
            var fail = true
            val store = LearningStore("family|$identity",FileLearningStorage(directory))
            val calls = mutableListOf<Triple<String,String,JsonObject?>>()
            val model = FamilyModel(identity,{identity},store) { path,method,body ->
                calls += Triple(path,method,body)
                if (fail) error("offline")
                buildJsonObject { put("status","changed") }
            }
            model.select(buildJsonObject { put("child_id","not-the-password-target") })
            assertFailsWith<IllegalArgumentException> { model.changeCredentials("old-password","界".repeat(43)) }
            assertTrue(calls.isEmpty())
            assertFailsWith<IllegalStateException> { model.changeCredentials("old-password","next-private-password") }
            assertTrue(model.pending.isEmpty()); assertTrue(model.draftFields.isEmpty())
            assertTrue(store.pending.isEmpty()); assertTrue(store.drafts.isEmpty())
            fail=false
            model.changeCredentials("old-password","next-private-password")
            assertEquals(Triple("/family/credentials/change","POST",buildJsonObject {
                put("current_password","old-password");put("new_password","next-private-password")
            }),calls.last())
            identity="api|another"
            assertFailsWith<IllegalStateException> { model.changeCredentials("old-password","next-private-password") }
            assertEquals(2,calls.size)
        } finally { directory.deleteRecursively() }
    }
    @Test fun explicitRetrySurvivesDiskRestartAndNeverCrossesScopeOrChild() = runTest {
        val directory = File(".family-draft-test-${java.util.UUID.randomUUID()}")
        try {
            var identity = "api|parent"
            var fail = true
            val posts = mutableListOf<JsonObject>()
            fun open(scope: String) = FamilyModel(scope, { identity },
                LearningStore("family|$scope", FileLearningStorage(directory))) { _, method, body ->
                if (method == "POST") { posts += body!!; if (fail) error("offline") }
                JsonObject(emptyMap())
            }
            fun child(id: String) = buildJsonObject { put("child_id", id) }
            val first = open(identity)
            first.select(child("a"))
            first.saveField("capture:a:stem","unsent text")
            first.saveField("proposal:a:name","plan")
            first.saveField("code","not persisted"); first.saveField("password","not persisted")
            first.run { first.stableWrite("capture","/family/children/a/mistakes", buildJsonObject { put("subject_id",1); put("content",buildJsonObject { put("stem_text","immutable") }) }) }
            val restored = open(identity)
            assertEquals("unsent text",restored.draftFields["capture:a:stem"])
            assertEquals("plan",restored.draftFields["proposal:a:name"])
            assertFalse("code" in restored.draftFields)
            assertTrue(open("other-api|parent").draftFields.isEmpty())
            assertTrue(open("api|another").pending.isEmpty())
            restored.select(child("b")); assertFalse(restored.locked("capture"))
            assertTrue(restored.pending.containsKey("capture:a"))
            restored.select(child("a")); identity="api|another"
            restored.run { restored.stableWrite("capture","/family/children/a/mistakes",buildJsonObject { put("subject_id",2) }) }
            assertEquals(1,posts.size)
            identity="api|parent"; fail=false
            restored.run { restored.stableWrite("capture","/family/children/a/mistakes",buildJsonObject { put("subject_id",2) }) }
            assertEquals(posts.first(),posts.last()); assertTrue(open(identity).pending.isEmpty())
            restored.purgeDrafts(); assertTrue(open(identity).draftFields.isEmpty())
        } finally { directory.deleteRecursively() }
    }
}
