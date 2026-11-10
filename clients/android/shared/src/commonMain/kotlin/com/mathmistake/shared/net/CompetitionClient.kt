package com.mathmistake.shared.net

import com.mathmistake.shared.model.Assignment
import com.mathmistake.shared.model.CompetitionTag
import com.mathmistake.shared.model.CompetitionTagPage
import com.mathmistake.shared.model.CompetitionTrack
import com.mathmistake.shared.model.CompetitionTrackPage
import com.mathmistake.shared.model.CompetitionTree
import com.mathmistake.shared.model.ContentDocument
import com.mathmistake.shared.model.ContentPage
import com.mathmistake.shared.model.CreatePracticeSetResponse
import com.mathmistake.shared.model.PracticeSetResult
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.put

typealias CompetitionRequest = suspend (path: String, method: String, body: JsonElement?, expectedScope: String?) -> JsonObject

class CompetitionClient(
    private val request: CompetitionRequest,
    private val scope: suspend () -> String?,
) {
    private val json = Json { ignoreUnknownKeys = true }

    private suspend inline fun call(
        path: String,
        method: String = "GET",
        body: JsonElement? = null,
    ): JsonObject = request(path, method, body, scope())

    suspend fun tracks(): CompetitionTrackPage = json.decodeFromJsonElement(call("/competition/tracks"))

    suspend fun setEnrollment(trackId: Int, joined: Boolean): CompetitionTrack {
        val result = call("/competition/tracks/$trackId/enrollment", "PUT", buildJsonObject { put("joined", joined) })
        return json.decodeFromJsonElement(result.getValue("track"))
    }

    suspend fun tree(trackId: Int): CompetitionTree =
        json.decodeFromJsonElement(call("/competition/tracks/$trackId/tree"))

    suspend fun tags(subjectId: Int = 0, facet: String = ""): CompetitionTagPage {
        val query = buildList {
            add("limit=200")
            if (subjectId > 0) add("subject_id=$subjectId")
            if (facet.isNotBlank()) add("facet=$facet")
        }.joinToString("&")
        return json.decodeFromJsonElement(call("/competition/tags?$query"))
    }

    suspend fun content(
        kind: String,
        scope: String = "published",
        subjectId: Int = 0,
        trackId: Int = 0,
        kpId: Long = 0,
    ): ContentPage {
        val query = buildList {
            add("kind=$kind")
            add("scope=$scope")
            add("limit=50")
            if (subjectId > 0) add("subject_id=$subjectId")
            if (trackId > 0) add("track_id=$trackId")
            if (kpId > 0) add("kp_id=$kpId")
        }.joinToString("&")
        return json.decodeFromJsonElement(call("/knowledge/content?$query"))
    }

    suspend fun document(id: String, kind: String, reveal: Boolean = false): ContentDocument =
        json.decodeFromJsonElement(call("/knowledge/content/$id?kind=$kind&reveal=$reveal"))

    suspend fun save(
        id: String,
        kind: String,
        subjectId: Int,
        revision: Int,
        body: JsonObject,
    ): ContentDocument {
        val payload = buildJsonObject {
            put("id", id)
            put("kind", kind)
            put("subject_id", subjectId)
            put("base_revision", revision)
            put(kind, body)
        }
        return json.decodeFromJsonElement(call(
            if (revision == 0) "/knowledge/content" else "/knowledge/content/$id",
            if (revision == 0) "POST" else "PUT",
            payload,
        ))
    }

    suspend fun action(
        action: String,
        document: ContentDocument,
        extra: JsonObject = JsonObject(emptyMap()),
    ): ContentDocument {
        val body = buildJsonObject {
            put("kind", document.kind)
            put("base_revision", document.revision)
            extra.forEach { (key, value) -> put(key, value) }
        }
        return json.decodeFromJsonElement(call("/knowledge/content/${document.id}/$action", "POST", body))
    }

    suspend fun createPractice(
        paper: ContentDocument? = null,
        problems: List<ContentDocument> = emptyList(),
        requestId: String,
    ): CreatePracticeSetResponse {
        val body = buildJsonObject {
            put("source", "BANK")
            put("bank_request_id", requestId)
            if (paper != null) {
                put("bank_paper_id", paper.id)
                put("bank_paper_revision", paper.publishedRevision ?: paper.revision)
            } else {
                put("bank_problems", buildJsonArray {
                    problems.forEach { problem ->
                        add(buildJsonObject {
                            put("content_id", problem.id)
                            put("revision", problem.publishedRevision ?: problem.revision)
                        })
                    }
                })
            }
        }
        return json.decodeFromJsonElement(call("/practice/sets", "POST", body))
    }

    suspend fun createAssignment(
        classId: String,
        title: String,
        paper: ContentDocument,
        review: Boolean,
    ): Assignment {
        val body = buildJsonObject {
            put("title", title)
            put("kind", "bank_paper")
            put("bank_paper_id", paper.id)
            put("bank_paper_revision", paper.publishedRevision ?: paper.revision)
            put("answer_review_enabled", review)
            put("time_limit_s", (paper.paper?.durationMinutes ?: 60) * 60)
        }
        return json.decodeFromJsonElement(call("/classes/$classId/assignments", "POST", body))
    }

    suspend fun shareAnswers(assignmentId: String, shared: Boolean): Assignment {
        val body = buildJsonObject { put("shared", shared) }
        return json.decodeFromJsonElement(call("/me/assignments/$assignmentId/answer-share", "PUT", body))
    }

    suspend fun answers(assignmentId: String, studentId: String): PracticeSetResult =
        json.decodeFromJsonElement(call("/assignments/$assignmentId/students/$studentId/answers"))

    suspend fun reviewAnswer(
        assignmentId: String,
        studentId: String,
        attemptId: String,
        ratio: Double,
        comment: String,
        version: Int,
    ) {
        val body = buildJsonObject {
            put("score_ratio", ratio)
            put("comment", comment)
            put("expected_version", version)
        }
        call("/assignments/$assignmentId/students/$studentId/answers/$attemptId/review", "POST", body)
    }

    suspend fun reviewers(): List<JsonObject> =
        call("/knowledge/content/reviewers")["items"]?.let { json.decodeFromJsonElement<List<JsonObject>>(it) } ?: emptyList()

    suspend fun grantReviewer(
        id: String,
        userId: String,
        kind: String,
        subjectId: Int,
        trackId: Int,
        stage: String,
        evidence: String,
    ) {
        val body = buildJsonObject {
            put("id", id)
            put("user_id", userId)
            put("kind", kind)
            put("subject_id", subjectId)
            put("track_id", trackId)
            put("stage", stage)
            put("evidence_note", evidence)
        }
        call("/knowledge/content/reviewers", "POST", body)
    }

    suspend fun revokeReviewer(id: String, reason: String) {
        call("/knowledge/content/reviewers/$id/revoke", "POST", buildJsonObject { put("reason", reason) })
    }
}
