package com.mathmistake.shared.ui

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.*
import kotlin.test.*

class FocusSessionTest {
    companion object {
        const val DEVICE = "11111111-1111-4111-8111-111111111111"
        const val ID = "22222222-2222-4222-8222-222222222222"
    }
    private class Server {
        var now = 0L
        var wall = 0L
        var revision = 1
        var account = true
        var conflict = false
        var status = "working"
        var owner = DEVICE
        var reminder: JsonElement = JsonNull
        var entered: CompletableDeferred<Unit>? = null
        var release: CompletableDeferred<Unit>? = null
        val calls = mutableListOf<Triple<String, String, JsonObject?>>()
        val timer = FocusSession(DEVICE, send = { path, method, body ->
            calls += Triple(path, method, body)
            if (path.endsWith("/heartbeat") && release != null) {
                entered?.complete(Unit); release!!.await()
            }
            check(!conflict || method != "POST") { "409 revision" }
            if (method == "POST") {
                revision++
                when (body?.get("action").analyticsText()) {
                    "pause", "skip_break" -> status = "paused"
                    "resume" -> { status = "working"; owner = DEVICE }
                    "start_break" -> status = "resting"
                    "end" -> status = "ended"
                }
            }
            buildJsonObject {
                put("session", if (method == "DELETE") JsonNull else buildJsonObject {
                    put("id", ID); put("device_id", owner); put("revision", revision); put("status", status)
                    put("goal", "练习"); put("work_minutes", 25); put("break_minutes", 5)
                    put("reminders_enabled", true); put("time_zone", "Asia/Shanghai")
                    put("work_elapsed_seconds", 15); put("work_remaining_seconds", 120)
                    put("lease_until", "2026-10-30T00:00:45Z"); put("break_until", "2026-10-30T00:05:00Z")
                })
                put("reminder", reminder); put("server_time", "2026-10-30T00:00:00Z")
                put("owner_only", true); put("future_extra", true)
            }
        }, sameAccount = { account }, clock = { now }, wallClock = { wall })
    }
    @Test fun exactContractWithoutAnalyticsConsent() = runTest {
        val f = Server(); val s = f.timer
        s.reload()
        assertEquals(Triple("/learning/sessions/current", "GET", null), f.calls.last())
        s.start("数学")
        val create = f.calls.last().third!!
        assertEquals("/learning/sessions", f.calls.last().first)
        assertNotNull(java.util.UUID.fromString(create["id"].analyticsText()))
        assertEquals(DEVICE, create["device_id"].analyticsText())
        assertEquals(JsonPrimitive(25), create["work_minutes"])
        assertEquals(JsonPrimitive(5), create["break_minutes"])
        assertEquals(JsonPrimitive(false), create["reminders_enabled"])
        s.command("configure", work = 30, rest = 6, reminders = false, zone = "Europe/London")
        val body = f.calls.last().third!!
        assertEquals("/learning/sessions/$ID/commands", f.calls.last().first)
        assertEquals(JsonPrimitive(2), body["expected_revision"])
        assertEquals(JsonPrimitive(DEVICE), body["device_id"])
        assertNotNull(java.util.UUID.fromString(body["request_id"].analyticsText()))
        assertNotEquals(ID, body["request_id"].analyticsText())
        assertNull(body["id"])
        assertEquals(JsonPrimitive("Europe/London"), body["time_zone"])
        assertTrue(f.calls.all { it.first.startsWith("/learning/sessions") })
    }
    @Test fun foregroundPulseBackgroundPauseAndRestorationNeverAutoResume() = runTest {
        val f = Server(); val s = f.timer
        s.start(""); f.now = 15000; s.tick()
        assertEquals(Triple("/learning/sessions/$ID/heartbeat", "POST", buildJsonObject {
            put("device_id", DEVICE); put("expected_revision", 2)
        }), f.calls.last())
        s.background()
        assertEquals(JsonPrimitive("background"), f.calls.last().third?.get("reason"))
        assertFalse(s.active)
        s.foregrounded(); f.now = 30000; s.tick()
        assertEquals("GET", f.calls.last().second); assertFalse(s.active)
        f.status = "working"; s.reload(); s.command("configure", work = 30)
        assertFalse(s.active)
        s.command("resume"); assertTrue(s.active)
    }
    @Test fun backgroundSerializesWithInFlightHeartbeat() = runTest {
        val f = Server(); val s = f.timer
        s.start(""); f.now = 15000
        f.entered = CompletableDeferred(); f.release = CompletableDeferred()
        val pulse = async(start = CoroutineStart.UNDISPATCHED) { s.tick() }
        f.entered!!.await()
        val background = async(start = CoroutineStart.UNDISPATCHED) { s.background() }
        assertFalse(s.active)
        f.release!!.complete(Unit); pulse.await(); background.await()
        assertEquals(JsonPrimitive("pause"), f.calls.last().third?.get("action"))
        assertEquals(JsonPrimitive(3), f.calls.last().third?.get("expected_revision"))
        assertFalse(s.active)
    }
    @Test fun stableReminderIDsNullIsQuietAndBreakRequiresContinue() = runTest {
        val f = Server(); val s = f.timer
        f.reminder = buildJsonObject { put("id", "due"); put("kind", "break_due"); put("title", "该休息了") }
        s.start(""); assertTrue(s.prompt!!.contains("该休息了"))
        f.now = 15000; s.tick(); assertNull(s.prompt)
        f.reminder = JsonNull; s.command("start_break")
        assertFalse(s.active); assertEquals(300L, s.breakSeconds); assertNull(s.prompt)
        f.status = "paused"
        f.reminder = buildJsonObject { put("id", "ready"); put("kind", "resume_ready"); put("title", "休息结束") }
        f.now = 30000; s.tick()
        assertTrue(s.prompt!!.contains("休息结束")); assertFalse(s.active)
    }
    @Test fun expiredLeaseAndSleepBoundCountdownWithoutFabricatingWork() = runTest {
        val f = Server(); val s = f.timer
        s.start(""); f.now = 90000
        assertEquals(75L, s.remainingSeconds); assertEquals(15L, s.confirmedSeconds)
        s.tick(); assertFalse(s.active); assertEquals("GET", f.calls.last().second)
        assertFalse(f.calls.any { it.first.endsWith("/heartbeat") })
    }
    @Test fun staleConflictReloadDoesNotReplayAndTakeoverIsExplicit() = runTest {
        val f = Server(); val s = f.timer
        s.start(""); f.conflict = true
        assertFailsWith<IllegalStateException> { s.command("pause") }
        assertEquals("/learning/sessions/current", f.calls.last().first)
        assertFalse(s.active)
        assertEquals(1, f.calls.count { it.third?.get("action") == JsonPrimitive("pause") })
        f.conflict = false; f.owner = "other"; s.reload(); f.now = 15000; s.tick()
        assertFalse(s.owner); assertEquals("GET", f.calls.last().second)
        s.command("resume"); assertTrue(s.owner); assertTrue(s.active)
        s.deleteData()
        assertEquals(Triple("/learning/sessions/data", "DELETE", JsonObject(emptyMap())), f.calls.last())
        assertNull(s.session); assertNull(s.prompt)
    }
    @Test fun accountSwitchAndInvalidatedLateResponseCannotResurrectTimer() = runTest {
        val f = Server(); val s = f.timer
        s.start(""); f.account = false; f.now = 15000; s.tick()
        assertNull(s.session); assertNull(s.prompt); assertFalse(s.active)
        lateinit var late: FocusSession
        late = FocusSession(DEVICE, send = { _, _, _ ->
            late.invalidate()
            buildJsonObject { put("session", buildJsonObject { put("device_id", DEVICE); put("status", "working") }) }
        }, sameAccount = { true })
        assertFailsWith<IllegalStateException> { late.reload() }
        assertNull(late.session); assertFalse(late.active)
        var guardFailure = false
        val guarded = FocusSession(DEVICE, send = { _, _, _ ->
            buildJsonObject {
                put("session", buildJsonObject {
                    put("id", ID); put("status", "working"); put("device_id", DEVICE); put("revision", 1)
                })
            }
        }, sameAccount = { check(!guardFailure); true })
        guarded.start(""); guardFailure = true
        assertFailsWith<IllegalStateException> { guarded.tick() }
        assertFalse(guarded.active); assertNull(guarded.session)
    }
    @Test fun backgroundFailureAndHeartbeatConflictStopWithoutReplay() = runTest {
        val f = Server(); val s = f.timer
        s.start(""); f.conflict = true; s.background(); assertFalse(s.active)
        assertFailsWith<IllegalStateException> { s.command("resume") }
        s.foregrounded(); f.now = 15000; s.tick()
        assertFalse(f.calls.any { it.first.endsWith("/heartbeat") })
        f.conflict = false; s.command("resume"); f.conflict = true; f.now = 30000
        assertFailsWith<IllegalStateException> { s.tick() }
        assertFalse(s.active); assertEquals("/learning/sessions/current", f.calls.last().first)
        assertEquals(1, f.calls.count { it.first.endsWith("/heartbeat") })
    }
    @Test fun stoppedMonotonicClockAndWallClockJumpRequireRefresh() = runTest {
        val f = Server(); val s = f.timer
        s.start(""); f.now = 1000; f.wall = 90000; s.tick()
        assertFalse(s.active); assertEquals("GET", f.calls.last().second)
        s.read(ID); assertEquals("/learning/sessions/$ID", f.calls.last().first)
    }
}
