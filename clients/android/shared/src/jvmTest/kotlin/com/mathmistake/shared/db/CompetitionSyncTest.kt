package com.mathmistake.shared.db

import com.mathmistake.shared.model.PullChange
import com.mathmistake.shared.model.SyncOps
import com.mathmistake.shared.model.SyncScopes
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals

class CompetitionSyncTest {
    @Test
    fun catalogAndBankEntitiesPersistWithSchemaAliases() = runTest {
        val store = SqlDelightLocalStore(createSyncDatabase(":memory:"))
        store.applyChanges(
            SyncScopes.CATALOG,
            listOf(
                PullChange(1, "competition_track", "1", SyncOps.UPSERT, payload = JsonObject(mapOf("id" to JsonPrimitive(1), "name" to JsonPrimitive("数学竞赛")))),
                PullChange(2, "competition_node", "101", SyncOps.UPSERT, payload = JsonObject(mapOf("id" to JsonPrimitive(101), "track_id" to JsonPrimitive(1), "name" to JsonPrimitive("数论")))),
                PullChange(3, "competition_edge", "201", SyncOps.UPSERT, payload = JsonObject(mapOf("id" to JsonPrimitive(201), "from_kp" to JsonPrimitive(100), "to_kp" to JsonPrimitive(101)))),
            ),
        )
        store.applyChanges(
            SyncScopes.PRACTICE_DATA,
            listOf(
                PullChange(1, "bank_practice_attempt", "attempt-1", SyncOps.UPSERT, payload = JsonObject(mapOf("id" to JsonPrimitive("attempt-1"), "score_ratio" to JsonPrimitive(0.5)))),
            ),
        )
        assertEquals("数学竞赛", store.getEntity(SyncScopes.CATALOG, "1", "competition_track")?.payload?.get("name")?.toString()?.trim('"'))
        assertEquals("0.5", store.getEntity(SyncScopes.PRACTICE_DATA, "attempt-1", "bank_practice_attempt")?.payload?.get("score_ratio")?.toString())
    }
}
