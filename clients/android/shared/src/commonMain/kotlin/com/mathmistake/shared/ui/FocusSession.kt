package com.mathmistake.shared.ui

import com.mathmistake.shared.time.UtcTime
import com.mathmistake.shared.currentEpochSec
import kotlinx.coroutines.CompletableDeferred
import kotlinx.serialization.json.*
import kotlin.time.TimeSource

/** Manual online-only timer. No consent, commands or derived history is persisted. */
class FocusSession(
    val deviceId: String,
    private val send: suspend (String, String, JsonObject?) -> JsonObject,
    private val sameAccount: suspend () -> Boolean,
    private val clock: () -> Long = { origin.elapsedNow().inWholeMilliseconds },
    private val wallClock: () -> Long = { currentEpochSec() * 1000 },
) {
    companion object { private val origin = TimeSource.Monotonic.markNow() }
    var session: JsonObject? = null; private set
    var reminder: JsonObject? = null; private set
    var prompt: String? = null; private set
    var active = false; private set
    var foreground = true; private set
    var busy = false; private set
    private var generation = 0
    private var received = 0L
    private var lastTick = 0L
    private var lastWallTick = 0L
    private var lease = 0L
    private var serverTime = 0L
    private val seen = mutableSetOf<String>()
    private var idle = CompletableDeferred<Unit>().also { it.complete(Unit) }
    val status get() = session?.get("status").analyticsText().ifEmpty { "none" }
    val owner get() = session?.get("device_id").analyticsText() == deviceId
    val confirmedSeconds get() = number("work_elapsed_seconds")
    val remainingSeconds get() = (number("work_remaining_seconds") -
        if (active && status == "working") ((clock() - received) / 1000).coerceIn(0, lease) else 0).coerceAtLeast(0)
    val breakSeconds get() = (epoch(session?.get("break_until")) - serverTime -
        (clock() - received) / 1000).coerceAtLeast(0)
    private fun number(key: String) = (session?.get(key) as? JsonPrimitive)?.longOrNull ?: 0L
    private fun epoch(value: JsonElement?) = runCatching { UtcTime.parseIsoToEpochSec(value.analyticsText()) }.getOrDefault(0)
    fun suspendLocal() { foreground = false; active = false; prompt = null }
    fun invalidate() { generation++; active = false; session = null; reminder = null; prompt = null; seen.clear() }
    suspend fun validateScope(): Boolean {
        try {
            if (sameAccount()) return true
            invalidate(); return false
        } catch (e: Exception) {
            invalidate(); throw e
        }
    }
    private suspend fun request(path: String, method: String = "GET", body: JsonObject? = null) {
        val original = generation
        val began = clock()
        check(validateScope()) { "账号或环境已改变" }
        val value = send(path, method, body)
        check(validateScope() && generation == original) { "会话已关闭或账号已改变" }
        session = value["session"] as? JsonObject
        reminder = value["reminder"] as? JsonObject
        received = clock(); serverTime = epoch(value["server_time"])
        lastTick = received; lastWallTick = wallClock()
        lease = (epoch(session?.get("lease_until")) - serverTime - (received - began) / 1000).coerceAtLeast(0)
        if (!owner || status != "working" || !foreground) active = false
        prompt = null
        reminder?.get("id").analyticsText().takeIf { it.isNotEmpty() }?.let { id ->
            if (foreground && seen.add(id)) prompt =
                "${reminder?.get("title").analyticsText()}\n${reminder?.get("reason").analyticsText()}"
            if (seen.size > 64) seen.remove(seen.first())
        }
        if (status == "ended" || session == null) { active = false; prompt = null }
    }
    private suspend fun exclusive(action: suspend () -> Unit) {
        check(!busy) { "正在发送，请稍后操作" }
        busy = true
        idle = CompletableDeferred()
        try { action() } finally { busy = false; idle.complete(Unit) }
    }
    suspend fun reload() = exclusive { active = false; request("/learning/sessions/current") }
    suspend fun read(id: String) = exclusive {
        require(Regex("^[A-Za-z0-9_-]{1,64}$").matches(id))
        active = false; request("/learning/sessions/$id")
    }
    suspend fun start(goal: String, work: Int = 25, rest: Int = 5,
                      reminders: Boolean = false, zone: String = "Asia/Shanghai") = exclusive {
        val original = generation
        require(foreground && goal.length <= 200 && work in 5..120 && rest in 1..30 &&
            zone.isNotBlank() && zone != "Local") { "目标最多200字；学习5–120分钟，休息1–30分钟，IANA时区；请在前台开始" }
        try {
            request("/learning/sessions", "POST", buildJsonObject {
            put("id", randomUuidV4()); put("device_id", deviceId); put("goal", goal)
            put("work_minutes", work); put("break_minutes", rest)
            put("reminders_enabled", reminders); put("time_zone", zone)
            })
        } catch (e: Exception) {
            active = false
            if (generation == original) runCatching { request("/learning/sessions/current") }
            throw e
        }
        active = foreground && owner && status == "working"; lastTick = clock()
        lastWallTick = wallClock()
    }
    suspend fun command(action: String, reason: String = "manual", minutes: Int? = null,
                        work: Int? = null, rest: Int? = null, reminders: Boolean? = null, zone: String? = null,
                        goal: String? = null) = exclusive {
        val original = generation
        if(action=="switch_task")check(owner && goal!=null && goal.isNotBlank() && goal.length<=200) {
            "仅当前控制设备可切换，目标须为1–200字"
        }
        check(foreground || (action == "pause" && reason == "background")) { "请在前台明确操作" }
        val current = session ?: error("请先在线读取会话")
        val wasActive = active
        active = false; prompt = null
        val body = buildJsonObject {
            put("request_id", randomUuidV4()); put("action", action); put("device_id", deviceId)
            put("expected_revision", current.getValue("revision"))
            if (action == "pause") put("reason", reason)
            minutes?.let { put("minutes", it) }; work?.let { put("work_minutes", it) }
            rest?.let { put("break_minutes", it) }; reminders?.let { put("reminders_enabled", it) }
            zone?.let { put("time_zone", it) }
            goal?.let {put("goal",it.trim())}
        }
        try {
            request("/learning/sessions/${current["id"].analyticsText()}/commands", "POST", body)
            active = foreground && owner && status == "working" &&
                (action == "resume" || (wasActive && action in listOf("snooze", "configure")))
            lastTick = clock()
            lastWallTick = wallClock()
        } catch (e: Exception) {
            if (generation == original) runCatching { request("/learning/sessions/current") }
            active = false
            throw e
        }
    }
    suspend fun tick() {
        if (busy || !foreground || !validateScope()) return
        val now = clock()
        if (session != null && status != "ended" &&
            (now - lastTick > 20_000 || kotlin.math.abs(wallClock() - lastWallTick) > 20_000 ||
                (active && now - received >= lease * 1000))) {
            active = false; reload(); return
        }
        lastTick = now
        lastWallTick = wallClock()
        if (active && now - received >= 15_000) {
            exclusive {
                val original = generation
                val current = session ?: return@exclusive
                try {
                    request("/learning/sessions/${current["id"].analyticsText()}/heartbeat", "POST", buildJsonObject {
                        put("device_id", deviceId); put("expected_revision", current.getValue("revision"))
                    })
                } catch (e: Exception) {
                    active = false; prompt = null
                    if (generation == original) runCatching { request("/learning/sessions/current") }
                    throw e
                }
            }
        } else if (session != null && status != "ended" && now - received >= 15_000) {
            exclusive { request("/learning/sessions/current") }
        }
    }
    suspend fun background() {
        suspendLocal()
        val original = generation
        idle.await()
        if (generation != original || !validateScope()) return
        if (owner && status == "working") runCatching { command("pause", reason = "background") }
        prompt = null
    }
    suspend fun foregrounded() {
        foreground = true; active = false
        idle.await()
        reload()
    }
    suspend fun deleteData() = exclusive {
        active = false; prompt = null
        request("/learning/sessions/data", "DELETE", JsonObject(emptyMap())); invalidate()
    }
}
