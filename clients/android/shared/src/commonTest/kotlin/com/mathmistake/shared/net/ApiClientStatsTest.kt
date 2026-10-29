package com.mathmistake.shared.net

import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.MockRequestHandleScope
import io.ktor.client.engine.mock.respond
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpMethod
import io.ktor.http.headersOf
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

private fun MockRequestHandleScope.statsJson(body: String) = respond(
    body,
    headers = headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString()),
)

class ApiClientStatsTest {
    private fun api(engine: MockEngine) =
        ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

    @Test
    fun overviewDecodesOverview() = runTest {
        var seenPath = ""
        var seenMethod: HttpMethod? = null
        val engine = MockEngine { request ->
            seenPath = request.url.encodedPath
            seenMethod = request.method
            statsJson("""{"total_mistakes":12,"mastered_count":5,"mastery_rate":0.42,"streak_days":4,"week_new_count":3,"week_review_count":9}""")
        }

        val overview = api(engine).statsOverview()

        assertEquals("/stats/overview", seenPath)
        assertEquals(HttpMethod.Get, seenMethod)
        assertEquals(12, overview.totalMistakes)
        assertEquals(5, overview.masteredCount)
        assertEquals(0.42, overview.masteryRate)
        assertEquals(4, overview.streakDays)
        assertEquals(3, overview.weekNewCount)
        assertEquals(9, overview.weekReviewCount)
    }

    @Test
    fun weaknessSendsSubjectAndTopAndDecodesItems() = runTest {
        var seenUrl = ""
        val engine = MockEngine { request ->
            seenUrl = request.url.toString()
            statsJson("""{"items":[{"kp":{"id":11,"name":"一元二次方程"},"mistake_count":6,"unmastered_count":3,"total_lapses":2,"weakness_score":4.5}]}""")
        }

        val items = api(engine).statsWeakness(subjectId = 1, top = 8)

        assertTrue("subject_id=1" in seenUrl)
        assertTrue("top=8" in seenUrl)
        val item = items.single()
        assertEquals(11, item.kp.id)
        assertEquals("一元二次方程", item.kp.name)
        assertEquals(6, item.mistakeCount)
        assertEquals(3, item.unmasteredCount)
        assertEquals(2, item.totalLapses)
        assertEquals(4.5, item.weaknessScore)
    }

    @Test
    fun trendSendsRangeAndSubjectAndDecodesPoints() = runTest {
        var seenUrl = ""
        val engine = MockEngine { request ->
            seenUrl = request.url.toString()
            statsJson("""{"points":[{"date":"2026-10-26","new_mistakes":2,"reviewed":7,"mastered":1}]}""")
        }

        val points = api(engine).statsTrend(range = "quarter", subjectId = 1)

        assertTrue("range=quarter" in seenUrl)
        assertTrue("subject_id=1" in seenUrl)
        val point = points.single()
        assertEquals("2026-10-26", point.date)
        assertEquals(2, point.newMistakes)
        assertEquals(7, point.reviewed)
        assertEquals(1, point.mastered)
    }
}
