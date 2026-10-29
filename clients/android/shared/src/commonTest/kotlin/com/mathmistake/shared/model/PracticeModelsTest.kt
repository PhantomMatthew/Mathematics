package com.mathmistake.shared.model

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * 练习域 DTO 编解码单测（openapi.yaml practice schemas）：
 * snake_case 对齐、可空字段（time_limit_s / score / finished_at / is_correct=null 判分中）、
 * 请求体 null 字段不编码（explicitNulls=false，与 ApiClient 的 Json 配置一致）。
 */
class PracticeModelsTest {
    @Test
    fun gradingFeedbackIsOptionalAndVisibleOnlyWhenFinishedAndGraded() {
        val old = Json.decodeFromString<PracticeResultItem>("""{"item_id":"i1"}""")
        assertEquals("", old.gradingComment)
        assertNull(old.visibleGradingComment(finished = true))
        val item = Json.decodeFromString<PracticeResultItem>(
            """{"item_id":"i1","is_correct":false,"grading_comment":"<b>注意符号</b>"}""",
        )
        assertEquals("<b>注意符号</b>", item.visibleGradingComment(finished = true))
        assertNull(item.visibleGradingComment(finished = false))
        assertNull(item.copy(isCorrect = null).visibleGradingComment(finished = true))
        assertNull(item.copy(gradingComment = " \n ").visibleGradingComment(finished = true))
    }


    // 与 ApiClient 的 Json 配置一致：宽松解码 + null 不编码 + 默认字段编码
    private val json = Json {
        ignoreUnknownKeys = true
        explicitNulls = false
        encodeDefaults = true
    }

    @Test
    fun practiceSetDecodesSnakeCaseAndNullableFields() {
        val set = json.decodeFromString<PracticeSet>(
            """{"id":"s1","title":"错题变式练习","source":"MANUAL","subject_id":1,""" +
                """"status":"READY","total_count":4,"time_limit_s":600,"score":null,""" +
                """"created_at":"2026-10-11T08:00:00Z","finished_at":null}""",
        )
        assertEquals("s1", set.id)
        assertEquals(PracticeSource.MANUAL, set.source)
        assertEquals(PracticeSetStatus.READY, set.status)
        assertEquals(4, set.totalCount)
        assertEquals(600, set.timeLimitS)
        assertNull(set.score)
        assertNull(set.finishedAt)
    }

    @Test
    fun practiceSetDecodesMissingNullableFieldsAsNull() {
        // time_limit_s / score / finished_at 缺省（不限时、未判分、未完成）
        val set = json.decodeFromString<PracticeSet>(
            """{"id":"s2","title":"t","source":"SMART","subject_id":1,"status":"GENERATING",""" +
                """"total_count":0,"created_at":"2026-10-11T08:00:00Z"}""",
        )
        assertEquals(PracticeSetStatus.GENERATING, set.status)
        assertNull(set.timeLimitS, "time_limit_s 缺省应为 null（不限时）")
        assertNull(set.score)
        assertNull(set.finishedAt)
    }

    @Test
    fun createRequestOmitsNullFieldsAndEncodesSnakeCase() {
        val body = json.encodeToString(
            CreatePracticeSetRequest(
                source = PracticeSource.MANUAL,
                mistakeIds = listOf("m1", "m2"),
                perMistake = 3,
                timeLimitS = null,
            ),
        )
        val obj = Json.parseToJsonElement(body).jsonObject
        assertEquals("MANUAL", obj["source"]!!.jsonPrimitive.content)
        assertEquals(listOf("m1", "m2"), obj["mistake_ids"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals(3, obj["per_mistake"]!!.jsonPrimitive.long)
        assertFalse("kp_id" in obj, "kp_id 为 null 不应编码（explicitNulls=false）")
        assertFalse("time_limit_s" in obj, "time_limit_s 为 null 不应编码")
    }

    @Test
    fun practiceSetDetailDecodesAnsweringViewWithoutAnswers() {
        // READY/IN_PROGRESS 答题视图：题目不含答案/解析（openapi.yaml 安全要点）
        val detail = json.decodeFromString<PracticeSetDetail>(
            """{"set":{"id":"s1","title":"t","source":"SMART","subject_id":1,"status":"IN_PROGRESS",""" +
                """"total_count":1,"created_at":"2026-10-11T08:00:00Z"},""" +
                """"items":[{"item_id":"i1","seq":1,"problem":{"id":"p1","stem_text":"1+1=?",""" +
                """"stem_latex":"1+1=?","images":[],"options":[{"key":"A","text":"2"},{"key":"B","text":"3"}]}}]}""",
        )
        assertEquals(PracticeSetStatus.IN_PROGRESS, detail.set.status)
        val item = detail.items.single()
        assertEquals("i1", item.itemId)
        assertEquals("1+1=?", item.problem.stemText)
        assertEquals(listOf("A", "B"), item.problem.options.map { it.key })
    }

    @Test
    fun resultItemDecodesIsCorrectNullAsPendingLlm() {
        // is_correct=null = 主观题 LLM 判分中；problem 判分后含完整解答
        val result = json.decodeFromString<PracticeSetResult>(
            """{"set":{"id":"s1","title":"t","source":"MANUAL","subject_id":1,"status":"FINISHED",""" +
                """"total_count":2,"score":50.0,"created_at":"2026-10-11T08:00:00Z",""" +
                """"finished_at":"2026-10-11T08:30:00Z"},""" +
                """"items":[""" +
                """{"item_id":"i1","seq":1,"user_answer":"A","is_correct":true,"graded_by":"AUTO",""" +
                """"duration_ms":4200,"source_mistake_id":"m1",""" +
                """"problem":{"id":"p1","mistake_id":"m1","confidence_score":0.9,""" +
                """"verify_method":"CROSS_MODEL","ai_generated":true,"created_at":"2026-10-11T08:01:00Z",""" +
                """"content":{"stem_text":"1+1=?","answer":"A","analysis":"略"}}},""" +
                """{"item_id":"i2","seq":2,"user_answer":"开放作答","is_correct":null,"graded_by":"LLM",""" +
                """"duration_ms":9000,"source_mistake_id":"m2",""" +
                """"problem":{"id":"p2","mistake_id":"m2","confidence_score":0.8,""" +
                """"verify_method":"NONE","ai_generated":true,"created_at":"2026-10-11T08:01:00Z",""" +
                """"content":{"stem_text":"证明题","answer":"…","analysis":"…"}}}]}""",
        )
        assertEquals(PracticeSetStatus.FINISHED, result.set.status)
        assertEquals(50.0, result.set.score)
        val (auto, llm) = result.items
        assertEquals(true, auto.isCorrect)
        assertEquals("AUTO", auto.gradedBy)
        assertEquals(4_200, auto.durationMs)
        assertEquals("A", auto.problem.content.answer, "判分后 problem.content 含完整解答")
        assertTrue(auto.problem.aiGenerated)
        assertNull(llm.isCorrect, "is_correct=null 应解码为 null（LLM 判分中）")
        assertEquals("LLM", llm.gradedBy)
        assertEquals("m2", llm.sourceMistakeId)
    }

    @Test
    fun submitAnswersRoundTripsSnakeCase() {
        val body = json.encodeToString(
            SubmitAnswersRequest(
                answers = listOf(
                    PracticeAnswer(itemId = "i1", userAnswer = "A", durationMs = 4200, attemptId = "att-1"),
                    PracticeAnswer(itemId = "i2", userAnswer = "主观作答"),
                ),
            ),
        )
        val arr = Json.parseToJsonElement(body).jsonObject["answers"]!!.jsonArray
        assertEquals(2, arr.size)
        val a0 = arr[0].jsonObject
        assertEquals("i1", a0["item_id"]!!.jsonPrimitive.content)
        assertEquals("A", a0["user_answer"]!!.jsonPrimitive.content)
        assertEquals(4_200, a0["duration_ms"]!!.jsonPrimitive.long)
        assertEquals("att-1", a0["attempt_id"]!!.jsonPrimitive.content, "幂等锚点序列化为 attempt_id")
        assertFalse("duration_ms" in arr[1].jsonObject, "duration_ms 为 null 不应编码")
        assertFalse("attempt_id" in arr[1].jsonObject, "attempt_id 为 null 不应编码")

        val decoded = json.decodeFromString<SubmitAnswersResponse>(
            """{"graded_auto":1,"pending_llm":1,"preliminary_score":50.0}""",
        )
        assertEquals(1, decoded.gradedAuto)
        assertEquals(1, decoded.pendingLlm)
        assertEquals(50.0, decoded.preliminaryScore)
    }

    @Test
    fun practiceSetPageDecodesCursorPageEnvelope() {
        val page = json.decodeFromString<PracticeSetPage>(
            """{"items":[{"id":"s1","title":"t","source":"SMART","subject_id":1,"status":"READY",""" +
                """"total_count":3,"created_at":"2026-10-11T08:00:00Z"}],""" +
                """"next_cursor":"c2","has_more":true}""",
        )
        assertEquals(1, page.items.size)
        assertEquals("c2", page.nextCursor)
        assertTrue(page.hasMore)
    }
}
