package com.mathmistake.shared.net

import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.MockRequestHandleScope
import io.ktor.client.engine.mock.respond
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.headersOf
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

private fun MockRequestHandleScope.knowledgeJson(body: String) = respond(
    body,
    headers = headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString()),
)

class ApiClientKnowledgeTest {
    private fun api(engine: MockEngine) =
        ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

    @Test
    fun detailDecodesStatsAndLinks() = runTest {
        var seenPath = ""
        val engine = MockEngine { request ->
            seenPath = request.url.encodedPath
            knowledgeJson("""{"kp":{"id":11,"name":"求根公式"},"summary":"公式摘要","formulas":["x=1"],"examples":["例1"],"prereqs":[{"id":10,"name":"方程"}],"successors":[],"my_stats":{"mistake_count":3,"unmastered_count":2,"status":"WEAK"}}""")
        }

        val detail = api(engine).knowledgePoint(11)

        assertEquals("/knowledge/points/11", seenPath)
        assertEquals("公式摘要", detail.summary)
        assertEquals(listOf("x=1"), detail.formulas)
        assertEquals(10, detail.prereqs.single().id)
        assertTrue(detail.successors.isEmpty())
        assertEquals("WEAK", detail.myStats.status)
        assertEquals(2, detail.myStats.unmasteredCount)
    }

    @Test
    fun lineageSendsDirectionAndDepthAndDecodesNodes() = runTest {
        var seenUrl = ""
        val engine = MockEngine { request ->
            seenUrl = request.url.toString()
            knowledgeJson("""{"root_id":11,"prereq_chain":[{"kp":{"id":10,"name":"方程"},"depth":1,"edge_type":"PREREQUISITE","my_status":"WEAK"}],"successors":[]}""")
        }

        val lineage = api(engine).knowledgeLineage(11, direction = "prereq", maxDepth = 4)

        assertTrue("direction=prereq" in seenUrl)
        assertTrue("max_depth=4" in seenUrl)
        assertEquals(11, lineage.rootId)
        assertEquals(10, lineage.prereqChain.single().kp.id)
        assertEquals("WEAK", lineage.prereqChain.single().myStatus)
        assertTrue(lineage.successors.isEmpty())
    }

    @Test
    fun diagnosisDecodesWeakPrereqsAndInvalidLineageDoesNotRequest() = runTest {
        var calls = 0
        val engine = MockEngine { request ->
            calls += 1
            knowledgeJson("""{"kp_id":11,"weak_prereqs":[{"kp":{"id":10,"name":"方程"},"depth":1,"unmastered_count":2,"total_lapses":3}],"advice":"先补前置"}""")
        }
        val client = api(engine)

        val diagnosis = client.knowledgeDiagnosis(11)
        assertEquals(11, diagnosis.kpId)
        assertEquals(3, diagnosis.weakPrereqs.single().totalLapses)
        assertEquals("先补前置", diagnosis.advice)
        assertFailsWith<IllegalArgumentException> { client.knowledgeLineage(11, maxDepth = 7) }
        assertFailsWith<IllegalArgumentException> { client.knowledgeLineage(11, direction = "invalid") }
        assertEquals(1, calls)
    }
}
