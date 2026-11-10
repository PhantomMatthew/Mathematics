package com.mathmistake.shared.model

import com.mathmistake.shared.net.CompetitionClient
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class CompetitionModelsTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun redactedProblemKeepsStemCodePartsAndRights() {
        val document = json.decodeFromString<ContentDocument>(
            """{"id":"11111111-1111-1111-1111-111111111111","kind":"problem","subject_id":1,"revision":3,"problem":{"title":"程序输出","stem":{"text":"题干"},"code_blocks":[{"language":"text","source":"print(1)"}],"parts":[{"label":"(1)","prompt":{"text":"输出什么"},"answer_type":"program_output","answer":"","solution":"","max_score":5}],"kp_ids":[101],"stages":["junior"],"difficulty":3,"proposed_tags":[{"key":"p1","facet":"topic","name":"程序阅读"}],"provenance":{"year":2025,"source_title":"授权样题"},"rights":{"license":"permission","rights_holder":"holder","evidence_note":"contract"}}}""",
        )
        assertEquals("print(1)", document.problem?.codeBlocks?.single()?.source)
        assertEquals("program_output", document.problem?.parts?.single()?.answerType)
        assertEquals("", document.problem?.parts?.single()?.answer)
        assertEquals("程序阅读", document.problem?.proposedTags?.single()?.name)
    }

    @Test
    fun bankPracticeSelectsAllProblemsAndStableRequestId() = runTest {
        lateinit var captured: JsonObject
        val client = CompetitionClient(
            request = { path, method, body, _ ->
                captured = body!!.jsonObject
                JsonObject(mapOf("set_id" to JsonPrimitive("set-1"), "status" to JsonPrimitive("GENERATING")))
            },
            scope = { "scope" },
        )
        val problems = listOf(
            ContentDocument(id = "p1", kind = "problem", publishedRevision = 2),
            ContentDocument(id = "p2", kind = "problem", publishedRevision = 4),
        )
        client.createPractice(problems = problems, requestId = "request-1")
        assertEquals("BANK", captured["source"]!!.jsonPrimitive.content)
        assertEquals("request-1", captured["bank_request_id"]!!.jsonPrimitive.content)
        assertEquals(listOf("p1", "p2"), captured["bank_problems"]!!.jsonArray.map { it.jsonObject["content_id"]!!.jsonPrimitive.content })
        assertFalse("bank_paper_id" in captured)
    }

    @Test
    fun answerShareAndTeacherReviewUseIndependentFields() = runTest {
        val calls = mutableListOf<Pair<String, JsonElement?>>()
        val client = CompetitionClient(
            request = { path, _, body, _ ->
                calls += path to body
                JsonObject(mapOf("id" to JsonPrimitive("assignment-1")))
            },
            scope = { "scope" },
        )
        client.shareAnswers("assignment-1", true)
        client.reviewAnswer("assignment-1", "student-1", "attempt-1", 0.5, "过程分", 2)
        assertEquals("/me/assignments/assignment-1/answer-share", calls[0].first)
        assertTrue(calls[0].second!!.jsonObject["shared"]!!.jsonPrimitive.content.toBoolean())
        assertEquals("/assignments/assignment-1/students/student-1/answers/attempt-1/review", calls[1].first)
        assertEquals("2", calls[1].second!!.jsonObject["expected_version"]!!.jsonPrimitive.content)
    }

    @Test
    fun reviewRatioOverridesAutomaticRatio() {
        val item = PracticeResultItem(
            itemId = "item-1", isCorrect = false, scoreRatio = 0.0,
            attemptId = "attempt-1", review = AttemptReview(attemptId = "attempt-1", scoreRatio = 0.5, version = 2),
        )
        assertEquals(0.5, item.effectiveScoreRatio)
        assertEquals("attempt-1", item.attemptId)
    }
}
