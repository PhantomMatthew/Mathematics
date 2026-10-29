package com.mathmistake.shared.db

import com.mathmistake.shared.knowledge.KnowledgeOverlayStat
import com.mathmistake.shared.knowledge.buildForest
import com.mathmistake.shared.knowledge.overlayStats
import com.mathmistake.shared.model.Mistake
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

/**
 * catalog 域读路径（jvm sqlite-jdbc 内存库）：
 * sync 下行落库 → fetchSubjects/fetchKnowledgePoints/fetchKnowledgeEdges 解码
 * → buildForest/overlayStats 组装（知识图谱与录入/导出学科筛选的数据源，§5.3/§9.3）。
 */
class CatalogReadPathTest {

    private lateinit var driver: app.cash.sqldelight.db.SqlDriver
    private lateinit var store: SqlDelightLocalStore

    @BeforeTest
    fun setUp() {
        driver = createSyncDriver(":memory:")
        store = SqlDelightLocalStore(SyncDatabase(driver))
    }

    @AfterTest
    fun tearDown() {
        driver.close()
    }

    @Test
    fun catalogPulledEntitiesAreReadableAsTreeAndFilters() = runTest {
        store.applyChanges(
            SyncScopes.CATALOG,
            listOf(
                catalogChange(1, "1", "subject", """{"id":1,"name":"数学","sort_order":1}"""),
                catalogChange(2, "2", "subject", """{"id":2,"name":"物理","sort_order":2}"""),
                catalogChange(3, "11", "knowledge_point", """{"id":11,"subject_id":1,"name":"第一章","level":1,"sort_order":1}"""),
                catalogChange(4, "12", "knowledge_point", """{"id":12,"subject_id":1,"parent_id":11,"name":"有理数","level":3,"sort_order":1}"""),
                catalogChange(5, "9", "knowledge_edge", """{"id":9,"from_kp":11,"to_kp":12,"type":"PREREQUISITE","weight":1.0}"""),
            ),
        )

        val subjects = store.fetchSubjects()
        assertEquals(listOf(1, 2), subjects.map { it.id })
        assertEquals("数学", subjects[0].name)

        val points = store.fetchKnowledgePoints()
        assertEquals(2, points.size)
        assertEquals(11L, points.first { it.id == 12L }.parentId)

        val forest = buildForest(subjects, points)
        assertEquals(listOf(11L), forest[0].roots.map { it.point.id })
        assertEquals(listOf(12L), forest[0].roots[0].children.map { it.point.id })

        val edges = store.fetchKnowledgeEdges()
        assertEquals(1, edges.size)
        assertEquals("PREREQUISITE", edges[0].type)
        assertEquals(12L, edges[0].toKp)
    }

    @Test
    fun overlayStatsReadsLocalMistakes() = runTest {
        store.applyChanges(
            SyncScopes.USER_DATA,
            listOf(
                catalogChange(1, "m1", "mistake", """{"id":"m1","subject_id":1,"kp_ids":[11,12],"mastery":"UNMASTERED"}"""),
                catalogChange(2, "m2", "mistake", """{"id":"m2","subject_id":1,"kp_ids":[11],"mastery":"MASTERED"}"""),
            ),
            // user_data scope：entity_type=mistake
        )

        val stats = overlayStats(store.fetchMistakes())

        assertEquals(KnowledgeOverlayStat(mistakeCount = 2, unmasteredCount = 1), stats[11])
        assertEquals(KnowledgeOverlayStat(mistakeCount = 1, unmasteredCount = 1), stats[12])
    }

    @Test
    fun captureMistakePersistsSelectedSubjectAndDifficulty() = runTest {
        val m = store.createLocalMistake(subjectId = 2, difficulty = 5, objectKey = "u1/2026-10/cap.jpg")

        assertEquals(2, m.subjectId)
        assertEquals(5, m.difficulty)
        // 本地行与上行 mutation payload 同构（§4.1 全量字段）：选择随录入链路进本地错题与 payload
        val pending = store.pendingMutations(SyncScopes.USER_DATA, 10).single()
        val payload = Json.decodeFromString<Mistake>(pending.payload!!.toString())
        assertEquals(2, payload.subjectId)
        assertEquals(5, payload.difficulty)
    }

    private fun catalogChange(seq: Long, id: String, entityType: String, payload: String) = PullChange(
        syncSeq = seq,
        entityType = entityType,
        entityId = id,
        op = SyncOps.UPSERT,
        updatedAt = "2026-10-11T08:00:00Z",
        payload = Json.parseToJsonElement(payload) as JsonObject,
    )
}
