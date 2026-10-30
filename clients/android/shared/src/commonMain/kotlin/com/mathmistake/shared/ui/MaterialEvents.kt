package com.mathmistake.shared.ui

import com.mathmistake.shared.currentEpochSec
import com.mathmistake.shared.time.UtcTime
import kotlinx.serialization.json.*
import com.mathmistake.shared.net.ApiHttpException

class MaterialEvents(
    private val deviceId: String,
    private val send: suspend (String, String, JsonObject?) -> JsonObject,
    private val sameAccount: suspend () -> Boolean,
) {
    private val pending = mutableListOf<Pair<Long, JsonObject>>()
    private var revision: JsonElement? = null
    private var generation = 0
    private var sending = false
    fun clear() { generation++; pending.clear(); revision = null }
    fun observe(preferences: JsonObject?) {
        val next = if (preferences?.get("enabled") == JsonPrimitive(true) &&
            preferences?.get("semantic_events_enabled") == JsonPrimitive(true) &&
            preferences?.get("events_policy_version") == JsonPrimitive("material-open-v1"))
            preferences?.get("revision") else null
        if (next != revision) { clear(); revision = next }
    }
    suspend fun opened(materialId: String) {
        val token = generation
        if (!sameAccount()) { clear(); return }
        if (token != generation) return
        val preferences = try { send("/learning/analytics/preferences", "GET", null) } catch (_: Exception) { return }
        if (!sameAccount() || token != generation) { clear(); return }
        observe(preferences)
        if (revision == null) return
        val now = currentEpochSec()
        pending.removeAll { now - it.first >= 86400 }
        if (pending.size >= 100) pending.removeAt(0)
        pending.add(now to buildJsonObject {
            put("id", randomUuidV4()); put("kind", "material.opened"); put("source_id", materialId)
            put("occurred_at", UtcTime.formatEpochSec(now))
        })
        flush()
    }
    suspend fun flush() {
        pending.removeAll {currentEpochSec()-it.first>=86400}
        val consent = revision ?: return
        if (sending || pending.isEmpty()) return
        sending = true
        val token = generation
        val batch = pending.take(20)
        try {
            if (!sameAccount()) { clear(); return }
            val result = send("/learning/analytics/events", "POST", buildJsonObject {
                put("device_id", deviceId); put("consent_revision", consent)
                put("events", JsonArray(batch.map { it.second }))
            })
            if (!sameAccount() || token != generation || result["consent_revision"] != consent) { clear(); return }
            val ids = batch.map { it.second["id"] }.toSet()
            pending.removeAll { it.second["id"] in ids }
        } catch (error: Exception) {
            if(error is ApiHttpException && error.status in 400..499 && error.status!=429)clear()
            if(!sameAccount())clear()
        }
        finally { sending = false }
    }
}
