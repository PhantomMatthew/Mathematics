package com.mathmistake.shared.db

import com.mathmistake.shared.model.PullChange
import com.mathmistake.shared.model.SyncOps
import com.mathmistake.shared.model.SyncScopes
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals

class CatalogCurriculaSyncTest {
    private lateinit var driver: app.cash.sqldelight.db.SqlDriver
    private lateinit var store: SqlDelightLocalStore

    @BeforeTest
    fun setUp() {
        driver = createSyncDriver(":memory:")
        store = SqlDelightLocalStore(SyncDatabase(driver))
    }

    @AfterTest
    fun tearDown() = driver.close()

    private fun change(seq: Long, id: String, type: String, op: String, payload: String?) = PullChange(
        syncSeq = seq, entityType = type, entityId = id, op = op, updatedAt = "2026-10-11T08:00:00Z",
        payload = payload?.let { Json.parseToJsonElement(it) as JsonObject },
    )

    @Test
    fun curriculumAndMappingPersistAndUnknownTypesIgnored() = runTest {
        store.applyChanges(
            SyncScopes.CATALOG,
            listOf(
                change(1, "10", "curriculum", SyncOps.UPSERT, """{"id":10,"subject_id":1,"code":"pep","name":"人教版","tenant_id":"t"}"""),
                change(2, "7", "kp_mapping", SyncOps.UPSERT, """{"id":7,"from_kp":1,"to_kp":2,"relation":"EQUIVALENT","weight":0.8}"""),
                change(3, "x", "future_entity", SyncOps.UPSERT, """{"id":1}"""),
            ),
        )
        assertEquals("人教版", store.fetchCurricula().single().name)
        assertEquals(2L, store.fetchKpMappings().single().toKp)

        store.applyChanges(SyncScopes.CATALOG, listOf(change(4, "10", "curriculum", SyncOps.DELETE, null)))
        assertEquals(0, store.fetchCurricula().size)
    }
}
