package com.exercitare.shared.ui

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*

interface LearningStorage {
    fun read(scope: String): String?
    fun write(scope: String, value: String)
}
expect fun platformLearningStorage(): LearningStorage

/** JSON-only REST queue, not the existing sync mutation protocol. */
class LearningStore(val scope: String, private val storage: LearningStorage = platformLearningStorage()) {
    @Serializable data class Draft(val revision: String, val fields: JsonObject)
    @Serializable data class Pending(
        val id: String, val key: String, val revision: String?, val path: String,
        val method: String, val body: JsonObject, val state: String = "queued", val error: String? = null,
        val attempts: Int = 0,
    )
    @Serializable private data class State(
        val drafts: Map<String, Draft> = emptyMap(), val pending: List<Pending> = emptyList(),
        val tutorRouteID: String = "",
    )
    private var data = storage.read(scope)?.let { Json.decodeFromString<State>(it) } ?: State()
    private var sending = false
    val drafts get() = data.drafts
    val pending get() = data.pending
    init {
        data = data.copy(pending = data.pending.map { if (it.state == "sending") it.copy(state = "queued") else it })
        persist()
    }
    private fun persist() { storage.write(scope, Json.encodeToString(State.serializer(), data)) }
    val tutorRouteID get() = data.tutorRouteID
    fun saveTutorRouteID(routeID: String) {
        data = data.copy(tutorRouteID = routeID)
        persist()
    }
    fun saveDraft(key: String, fields: JsonObject) {
        data = data.copy(drafts = data.drafts + (key to Draft(randomUuidV4(), fields)))
        persist()
    }
    fun discardDraft(key: String) {
        data = data.copy(drafts = data.drafts - key); persist()
    }
    fun enqueue(key: String, path: String, method: String, body: JsonObject): String {
        pending.firstOrNull { it.path == path && it.method == method && it.body == body }?.let { return it.id }
        val id = randomUuidV4()
        val frozen = Json.parseToJsonElement(body.toString()).jsonObject
        data = data.copy(pending = pending + Pending(id, key, drafts[key]?.revision, path, method, frozen))
        persist()
        return id
    }
    fun discard(id: String) { data = data.copy(pending = pending.filterNot { it.id == id }); persist() }
    fun retry(id: String) {
        data = data.copy(pending = pending.map { if (it.id == id && it.state != "conflict") it.copy(state = "queued", attempts = 0) else it })
        persist()
    }
    fun prepareAutomaticRetry() {
        data = data.copy(pending = pending.map {
            if (it.state == "failed" && it.attempts < 3) it.copy(state = "queued") else it
        })
        persist()
    }
    suspend fun replay(
        limit: Int = 3, sameAccount: suspend () -> Boolean,
        send: suspend (String, String, JsonObject) -> JsonObject,
    ): JsonObject? {
        if (sending) return null
        sending = true
        var result: JsonObject? = null
        try {
            repeat(limit) {
                val next = pending.firstOrNull() ?: return result
                if (next.state != "queued" || !sameAccount()) return result
                data = data.copy(pending = listOf(next.copy(state = "sending", attempts = next.attempts + 1)) + pending.drop(1)); persist()
                try {
                    result = send(next.path, next.method, next.body)
                    val remainingDrafts = if (drafts[next.key]?.revision == next.revision) drafts - next.key else drafts
                    data = data.copy(drafts = remainingDrafts, pending = pending.drop(1)); persist()
                } catch (e: Exception) {
                    val state = if ((e as? com.exercitare.shared.net.ApiHttpException)?.status == 409 ||
                        e.message.orEmpty().contains("409")) "conflict" else "failed"
                    data = data.copy(pending = listOf(next.copy(state = state, error = e.message, attempts = next.attempts + 1)) + pending.drop(1))
                    persist()
                    throw e
                }
            }
        } finally { sending = false }
        return result
    }
}
