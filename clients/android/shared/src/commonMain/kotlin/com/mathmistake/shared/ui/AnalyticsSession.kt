package com.mathmistake.shared.ui

import kotlinx.serialization.json.*
import io.ktor.http.encodeURLParameter

/** Online, owner-scoped, memory-only: never uses LearningStore or an automatic retry. */
class AnalyticsSession(
    private val send: suspend (String, String, JsonObject?) -> JsonObject,
    private val sameAccount: suspend () -> Boolean,
    private val materialEvents: MaterialEvents? = null,
) {
    var preferences: JsonObject? = null; private set
    var eventHistory: JsonObject? = null; private set
    var subscription: JsonObject? = null; private set
    var result: JsonObject? = null; private set
    var report: JsonObject? = null; private set
    var reports: List<JsonObject> = emptyList(); private set
    var cursor: String? = null; private set
    private val feedbackBodies = mutableMapOf<String, JsonObject>()
    private var generation = 0
    val enabled get() = preferences?.get("enabled") == JsonPrimitive(true)
    fun clearDerived() {
        subscription = null; result = null; report = null; reports = emptyList(); cursor = null
        eventHistory = null
        feedbackBodies.clear()
    }
    fun invalidate() { materialEvents?.clear(); generation++; preferences = null; clearDerived() }
    suspend fun validateScope(): Boolean {
        if (sameAccount()) return true
        invalidate(); return false
    }
    suspend fun request(path: String, method: String = "GET", body: JsonObject? = null): JsonObject {
        val originalGeneration = generation
        if (!sameAccount()) { invalidate(); error("账号或环境已改变，请关闭并重新打开") }
        val value = send(path, method, body)
        if (!sameAccount() || generation != originalGeneration) { invalidate(); error("账号或环境已改变，请关闭并重新打开") }
        return value
    }
    suspend fun readPreferences() {
        try {
            preferences = request("/learning/analytics/preferences")
            materialEvents?.observe(preferences)
            if (!enabled) clearDerived()
        } catch (e: Exception) { invalidate(); throw e }
    }
    suspend fun setEnabled(value: Boolean, eventsPolicy: String? = null) {
        if(!value||eventsPolicy=="")materialEvents?.clear()
        val revision = preferences?.get("revision") ?: error("先在线读取设置")
        try {
            preferences = request("/learning/analytics/preferences", "PUT", buildJsonObject {
                put("enabled", value); put("expected_revision", revision)
                if (eventsPolicy != null) put("events_policy_version", eventsPolicy)
            })
            materialEvents?.observe(preferences)
            if (!enabled) clearDerived()
        } catch (e: Exception) { invalidate(); throw e }
    }
    suspend fun analyze(days: Int) {
        check(enabled && days in listOf(7, 30, 90)) { "分析默认关闭，请本人明确开启" }
        result = null
        val value = request("/learning/analytics?days=$days")
        if (value["enabled"] == JsonPrimitive(true)) result = value else invalidate()
    }
    suspend fun readSubscription() { subscription = request("/learning/reports/subscription") }
    suspend fun subscribe(weekly: Boolean, monthly: Boolean, zone: String) {
        check(enabled) { "分析未开启" }
        val revision = subscription?.get("revision") ?: error("先在线读取订阅设置")
        try {
            subscription = request("/learning/reports/subscription", "PUT", buildJsonObject {
                put("weekly", weekly); put("monthly", monthly); put("time_zone", zone); put("expected_revision", revision)
            })
        } catch (e: Exception) { subscription = null; throw e }
    }
    suspend fun listReports(next: Boolean = false) {
        val after = if (next) cursor else null
        if (next && after == null) return
        if (!next) reports = emptyList()
        report = null
        val value = request("/learning/reports?limit=20" + (after?.let { "&cursor=${it.encodeURLParameter()}" } ?: ""))
        reports = reports + value["items"].analyticsRows()
        cursor = value["next_cursor"].analyticsText().ifEmpty { null }
    }
    suspend fun readReport(id: String) {
        require(Regex("^[A-Za-z0-9_-]{1,64}$").matches(id))
        report = null
        report = request("/learning/reports/$id")
    }
    suspend fun feedback(recommendation: String, response: String, note: String = "") {
        check(enabled)
        require(response in listOf("dismiss", "correct") && note.length <= 500)
        val key = "$recommendation:$response:$note"
        val body = feedbackBodies.getOrPut(key) {
            buildJsonObject {
                put("id", randomUuidV4()); put("recommendation_id", recommendation); put("response", response)
                if (note.isNotEmpty()) put("note", note)
            }
        }
        request("/learning/analytics/recommendations/feedback", "POST", body)
        result = null; report = null
    }
    suspend fun deleteData() {
        materialEvents?.clear()
        request("/learning/analytics/data", "DELETE", JsonObject(emptyMap()))
        invalidate()
    }
    suspend fun listEvents(next:Boolean=false) {
        val cursor=if(next)eventHistory?.get("next_cursor").analyticsText().ifEmpty{null} else null
        if(next&&cursor==null)return
        val value=request("/learning/analytics/events?limit=50${cursor?.let{"&cursor=${it.encodeURLParameter()}"}?:""}")
        eventHistory=buildJsonObject {
            put("items",JsonArray((if(next)eventHistory?.get("items").analyticsRows() else emptyList())+value["items"].analyticsRows()))
            value["next_cursor"]?.let{put("next_cursor",it)}
        }
    }
    companion object {
        fun sourcePath(kind: String, id: String?): String {
            if (kind == "daily") return "/learning/daily"
            require(id != null && Regex("^[A-Za-z0-9_-]{1,64}$").matches(id)) { "缺少来源 ID" }
            return when (kind) {
                "mistake" -> "/mistakes/$id"
                "work" -> "/learning/works/$id"
                "check" -> "/learning/checks/$id"
                "remediation" -> "/mistakes/$id/remediation"
                else -> error("未知来源，不能自动导航")
            }
        }
    }
}

internal fun JsonElement?.analyticsText() = (this as? JsonPrimitive)?.contentOrNull.orEmpty()
internal fun JsonElement?.analyticsRows() = (this as? JsonArray)?.mapNotNull { it as? JsonObject }.orEmpty()
