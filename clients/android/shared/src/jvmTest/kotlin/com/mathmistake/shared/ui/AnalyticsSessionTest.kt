package com.mathmistake.shared.ui

import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import kotlin.test.*

class AnalyticsSessionTest {
    private class Server {
        val calls = mutableListOf<Triple<String, String, JsonObject?>>()
        var fail = false
        var account = true
        val session = AnalyticsSession(send = { path, method, body ->
            calls += Triple(path, method, body)
            check(!fail) { "HTTP 409 / offline" }
            when {
                path == "/learning/analytics/preferences" -> buildJsonObject {
                    put("enabled", body?.get("enabled") ?: JsonPrimitive(false)); put("revision", 4)
                }
                path == "/learning/reports/subscription" -> buildJsonObject { put("revision", 8) }
                path.startsWith("/learning/reports?") -> buildJsonObject {
                    put("items", JsonArray(listOf(buildJsonObject { put("id", "one") }))); put("next_cursor", "page-2")
                }
                else -> buildJsonObject { put("enabled", true); put("status", "ready") }
            }
        }, sameAccount = { account })
        suspend fun enable() { session.readPreferences(); session.setEnabled(true) }
    }
    @Test fun defaultOffExplicitRevisionAndFailureClears() = runTest {
        val server = Server(); val s = server.session
        assertFalse(s.enabled)
        s.readPreferences()
        assertEquals(listOf("GET"), server.calls.map { it.second })
        assertFailsWith<IllegalStateException> { s.analyze(30) }
        s.setEnabled(true)
        assertEquals(Triple("/learning/analytics/preferences", "PUT",
            buildJsonObject { put("enabled", true); put("expected_revision", 4) }), server.calls.last())
        s.analyze(30)
        server.fail = true
        assertFailsWith<IllegalStateException> { s.setEnabled(false) }
        assertFalse(s.enabled); assertNull(s.result); assertNull(s.preferences)
    }
    @Test fun stableFeedbackRetryWithoutQueue() = runTest {
        val server = Server(); server.enable()
        server.fail = true
        assertFailsWith<IllegalStateException> { server.session.feedback("r1", "correct", "协助") }
        val first = server.calls.last().third
        server.fail = false
        server.session.feedback("r1", "correct", "协助")
        assertEquals("/learning/analytics/recommendations/feedback", server.calls.last().first)
        assertEquals(first, server.calls.last().third)
        assertNotNull(java.util.UUID.fromString(first!!["id"].analyticsText()))
    }
    @Test fun subscriptionExactBodyAndCursorAndPrivacyCleanup() = runTest {
        val server = Server(); server.enable(); val s = server.session
        s.readSubscription(); s.subscribe(true, false, "Europe/London")
        assertEquals(buildJsonObject {
            put("weekly", true); put("monthly", false); put("time_zone", "Europe/London"); put("expected_revision", 8)
        }, server.calls.last().third)
        s.listReports(); s.listReports(next = true)
        assertEquals("/learning/reports?limit=20&cursor=page-2", server.calls.last().first)
        assertEquals(2, s.reports.size)
        s.setEnabled(false)
        assertTrue(s.reports.isEmpty()); assertNull(s.subscription); assertNull(s.result)
        s.deleteData()
        assertEquals(Triple("/learning/analytics/data", "DELETE", JsonObject(emptyMap())), server.calls.last())
        assertFalse(server.calls.any { it.first.startsWith("/mistakes") || it.first.startsWith("/learning/daily") })
    }
    @Test fun accountSwitchDropsResultsAndSourcesUseRealRoutes() = runTest {
        val server = Server(); server.enable()
        server.session.analyze(7); server.account = false
        assertFailsWith<IllegalStateException> { server.session.readPreferences() }
        assertNull(server.session.result); assertNull(server.session.preferences)
        assertEquals("/learning/works/w1", AnalyticsSession.sourcePath("work", "w1"))
        assertEquals("/learning/checks/c1", AnalyticsSession.sourcePath("check", "c1"))
        assertEquals("/mistakes/m1/remediation", AnalyticsSession.sourcePath("remediation", "m1"))
        assertFailsWith<IllegalStateException> { AnalyticsSession.sourcePath("external", "m1") }
    }
    @Test fun invalidatedLateResponseCannotRestoreResults() = runTest {
        lateinit var s: AnalyticsSession
        s = AnalyticsSession(send = { path, _, _ ->
            if (path.contains("?days")) s.invalidate()
            buildJsonObject { put("enabled", true); put("revision", 1) }
        }, sameAccount = { true })
        s.readPreferences()
        assertFailsWith<IllegalStateException> { s.analyze(30) }
        assertNull(s.result); assertNull(s.preferences)
    }
}
