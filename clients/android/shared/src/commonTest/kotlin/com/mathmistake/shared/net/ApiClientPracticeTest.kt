package com.mathmistake.shared.net

import com.mathmistake.shared.model.CreatePracticeSetRequest
import com.mathmistake.shared.model.PracticeAnswer
import com.mathmistake.shared.model.PracticeSetStatus
import com.mathmistake.shared.model.PracticeSource
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.MockRequestHandleScope
import io.ktor.client.engine.mock.respond
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpMethod
import io.ktor.http.HttpStatusCode
import io.ktor.http.content.OutgoingContent
import io.ktor.http.headersOf
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

private fun MockRequestHandleScope.practiceJsonResp(
    body: String,
    status: HttpStatusCode = HttpStatusCode.OK,
) = respond(
    body,
    status,
    headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString()),
)

/**
 * ApiClient 练习域单测（MockEngine，openapi.yaml practice 域）：
 * 验证各方法的路径 / method / 请求体 / snake_case 解析。
 */
class ApiClientPracticeTest {

    private fun api(engine: MockEngine) =
        ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

    @Test
    fun createPracticeSetPostsBodyAndDecodes202() = runTest {
        var seenPath = ""
        var seenMethod: HttpMethod? = null
        var seenBody = ""
        val engine = MockEngine { req ->
            seenPath = req.url.encodedPath
            seenMethod = req.method
            seenBody = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            practiceJsonResp("""{"set_id":"s1","status":"GENERATING"}""", HttpStatusCode.Accepted)
        }

        val resp = api(engine).createPracticeSet(
            CreatePracticeSetRequest(
                source = PracticeSource.MANUAL,
                mistakeIds = listOf("m1", "m2"),
                perMistake = 3,
                timeLimitS = 600,
            ),
        )

        assertEquals("/practice/sets", seenPath)
        assertEquals(HttpMethod.Post, seenMethod)
        val body = Json.parseToJsonElement(seenBody).jsonObject
        assertEquals("MANUAL", body["source"]!!.jsonPrimitive.content)
        assertEquals(listOf("m1", "m2"), body["mistake_ids"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals(3, body["per_mistake"]!!.jsonPrimitive.long)
        assertEquals(600, body["time_limit_s"]!!.jsonPrimitive.long)
        assertEquals("s1", resp.setId)
        assertEquals(PracticeSetStatus.GENERATING, resp.status)
    }

    @Test
    fun createKnowledgePointSetOmitsMistakeIDs() = runTest {
        var seenBody = ""
        val engine = MockEngine { req ->
            seenBody = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            practiceJsonResp("""{"set_id":"s1","status":"GENERATING"}""", HttpStatusCode.Accepted)
        }

        api(engine).createPracticeSet(CreatePracticeSetRequest(source = PracticeSource.KP, kpId = 42))

        val body = Json.parseToJsonElement(seenBody).jsonObject
        assertEquals("KP", body["source"]!!.jsonPrimitive.content)
        assertEquals(42, body["kp_id"]!!.jsonPrimitive.long)
        assertNull(body["mistake_ids"])
    }

    @Test
    fun listPracticeSetsSendsQueryParamsAndDecodesPage() = runTest {
        var seenUrl = ""
        val engine = MockEngine { req ->
            seenUrl = req.url.toString()
            practiceJsonResp(
                """{"items":[{"id":"s1","title":"错题变式练习","source":"SMART","subject_id":1,""" +
                    """"status":"READY","total_count":4,"time_limit_s":600,""" +
                    """"created_at":"2026-10-11T08:00:00Z"}],"next_cursor":"c2","has_more":true}""",
            )
        }

        val page = api(engine).listPracticeSets(status = "READY", cursor = "c1", limit = 10)

        assertTrue("status=READY" in seenUrl, "status 过滤参数：$seenUrl")
        assertTrue("cursor=c1" in seenUrl, "游标参数：$seenUrl")
        assertTrue("limit=10" in seenUrl, "分页大小参数：$seenUrl")
        val set = page.items.single()
        assertEquals("s1", set.id)
        assertEquals(PracticeSetStatus.READY, set.status)
        assertEquals(600, set.timeLimitS)
        assertEquals("c2", page.nextCursor)
        assertTrue(page.hasMore)
    }

    @Test
    fun getPracticeSetDecodesAnsweringView() = runTest {
        var seenPath = ""
        var seenMethod: HttpMethod? = null
        val engine = MockEngine { req ->
            seenPath = req.url.encodedPath
            seenMethod = req.method
            practiceJsonResp(
                """{"set":{"id":"s1","title":"t","source":"SMART","subject_id":1,"status":"IN_PROGRESS",""" +
                    """"total_count":1,"created_at":"2026-10-11T08:00:00Z"},""" +
                    """"items":[{"item_id":"i1","seq":1,"problem":{"id":"p1","stem_text":"1+1=?",""" +
                    """"stem_latex":"1+1=?","images":[],"options":[{"key":"A","text":"2"}]}}]}""",
            )
        }

        val detail = api(engine).getPracticeSet("s1")

        assertEquals("/practice/sets/s1", seenPath)
        assertEquals(HttpMethod.Get, seenMethod)
        assertEquals(PracticeSetStatus.IN_PROGRESS, detail.set.status)
        assertEquals("i1", detail.items.single().itemId)
        assertEquals("1+1=?", detail.items.single().problem.stemText)
    }

    @Test
    fun submitPracticeAnswersPostsAnswersAndDecodesGradingSummary() = runTest {
        var seenPath = ""
        var seenBody = ""
        val engine = MockEngine { req ->
            seenPath = req.url.encodedPath
            seenBody = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            practiceJsonResp("""{"graded_auto":1,"pending_llm":1,"preliminary_score":50.0}""")
        }

        val resp = api(engine).submitPracticeAnswers(
            "s1",
            listOf(
                PracticeAnswer(itemId = "i1", userAnswer = "A", durationMs = 4200, attemptId = "att-1"),
                PracticeAnswer(itemId = "i2", userAnswer = "开放作答", durationMs = 9000, attemptId = "att-2"),
            ),
        )

        assertEquals("/practice/sets/s1/answers", seenPath)
        val answers = Json.parseToJsonElement(seenBody).jsonObject["answers"]!!.jsonArray
        assertEquals(2, answers.size)
        val a0 = answers[0].jsonObject
        assertEquals("i1", a0["item_id"]!!.jsonPrimitive.content)
        assertEquals("A", a0["user_answer"]!!.jsonPrimitive.content)
        assertEquals(4_200, a0["duration_ms"]!!.jsonPrimitive.long)
        assertEquals("att-1", a0["attempt_id"]!!.jsonPrimitive.content, "提交载荷必须带 attempt_id 幂等锚点")
        assertEquals("att-2", answers[1].jsonObject["attempt_id"]!!.jsonPrimitive.content)
        assertEquals(1, resp.gradedAuto)
        assertEquals(1, resp.pendingLlm)
        assertEquals(50.0, resp.preliminaryScore)
    }

    @Test
    fun getPracticeResultDecodesIsCorrectNullAsPending() = runTest {
        var seenPath = ""
        val engine = MockEngine { req ->
            seenPath = req.url.encodedPath
            practiceJsonResp(
                """{"set":{"id":"s1","title":"t","source":"MANUAL","subject_id":1,"status":"FINISHED",""" +
                    """"total_count":1,"score":null,"created_at":"2026-10-11T08:00:00Z",""" +
                    """"finished_at":"2026-10-11T08:30:00Z"},""" +
                    """"items":[{"item_id":"i1","seq":1,"user_answer":"开放作答","is_correct":null,""" +
                    """"graded_by":"LLM","duration_ms":9000,"source_mistake_id":"m1",""" +
                    """"problem":{"id":"p1","mistake_id":"m1","confidence_score":0.8,""" +
                    """"verify_method":"NONE","ai_generated":true,"created_at":"2026-10-11T08:01:00Z",""" +
                    """"content":{"stem_text":"证明题","answer":"…","analysis":"…"}}}]}""",
            )
        }

        val result = api(engine).getPracticeResult("s1")

        assertEquals("/practice/sets/s1/result", seenPath)
        assertEquals(PracticeSetStatus.FINISHED, result.set.status)
        assertNull(result.set.score)
        val item = result.items.single()
        assertNull(item.isCorrect, "is_correct=null = LLM 判分中")
        assertEquals("LLM", item.gradedBy)
        assertEquals("m1", item.sourceMistakeId)
        assertEquals("证明题", item.problem.content.stemText)
    }

    @Test
    fun practiceItemToMistakePostsAndDecodesMistake() = runTest {
        var seenPath = ""
        var seenMethod: HttpMethod? = null
        val engine = MockEngine { req ->
            seenPath = req.url.encodedPath
            seenMethod = req.method
            practiceJsonResp(
                """{"id":"m9","subject_id":1,"ocr_status":"DONE","source":"practice","difficulty":3,""" +
                    """"content":{"stem_text":"变式题","answer":"A"}}""",
                HttpStatusCode.Created,
            )
        }

        val mistake = api(engine).practiceItemToMistake("i1")

        assertEquals("/practice/items/i1/to-mistake", seenPath)
        assertEquals(HttpMethod.Post, seenMethod)
        assertEquals("m9", mistake.id)
        assertEquals("变式题", mistake.content.stemText)
    }
}
