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
    fun metadataSurvivesSnapshotRebuildAndIncrementalUpsertWithDynamicSubjects() = runTest {
        val payload = """
            {"id":99,"subject_id":99,"code":"primary-framework","name":"音乐框架（待审核）","stage":"primary",
             "metadata":{"version":"1.0.0-draft","grade_min":1,"grade_max":6,"course_scope":"core","review_status":"draft",
                         "based_on":"课程标准","reviewed_by":"pending-teacher-review","reviewed_at":"2026-10-29T00:00:00Z"}}
        """.trimIndent()
        store.applyChanges(SyncScopes.CATALOG, listOf(change(1, "99", "curriculum", SyncOps.UPSERT, payload)))
        val original = store.fetchCurricula().single()
        assertEquals("课程标准", original.metadata?.basedOn)
        store.rebuildScope(SyncScopes.CATALOG)
        store.applyChanges(SyncScopes.CATALOG, listOf(
            change(2, "99", "subject", SyncOps.UPSERT, """{"id":99,"name":"音乐"}"""),
            change(3, "99", "curricula", SyncOps.UPSERT, payload),
        ))
        assertEquals(original.metadata, store.fetchCurricula().single().metadata)
        assertEquals(listOf("音乐"), store.fetchSubjects().map { it.name })
        store.applyChanges(SyncScopes.CATALOG, listOf(
            change(4, "99", "curriculum", SyncOps.UPSERT, payload.replace("1.0.0-draft", "1.1.0-draft")),
        ))
        val updated = store.fetchCurricula().single()
        assertEquals("1.1.0-draft", updated.metadata?.version)
        assertEquals(6, updated.metadata?.gradeMax)
        assertEquals("pending-teacher-review", updated.metadata?.reviewedBy)
        assertEquals("2026-10-29T00:00:00Z", updated.metadata?.reviewedAt)
        assertEquals("草案（待审核）", updated.reviewLabel)
    }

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
