package com.mathmistake.shared.net

import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpMethod
import io.ktor.http.HttpStatusCode
import io.ktor.http.headersOf
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class ApiClientClassesTest {
    private val json = headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString())
    private fun api(engine: MockEngine) = ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

    @Test
    fun curriculaAndSelectionAndMappings() = runTest {
        val seen = mutableListOf<String>()
        val engine = MockEngine { req ->
            seen += "${req.method.value} ${req.url.encodedPath}"
            when (req.url.encodedPath) {
                "/knowledge/curricula" -> respond("""{"curricula":[{"id":10,"subject_id":1,"name":"人教版","deprecated":false,"tenant_id":""}],"selections":[{"subject_id":1,"curriculum_id":10}]}""", headers = json)
                "/knowledge/curricula/selection" -> respond("""{"selections":[]}""", headers = json)
                else -> respond("""{"kp_id":5,"mappings":[{"kp":{"id":9,"name":"等价点","curriculum_id":11},"relation":"EQUIVALENT","weight":0.9}]}""", headers = json)
            }
        }
        val c = api(engine)
        val resp = c.curricula()
        assertEquals("人教版", resp.curricula.single().name)
        assertEquals(10, resp.selections.single().curriculumId)
        assertTrue(c.setCurriculumSelection(1, 0).isEmpty())
        val m = c.knowledgeMappings(5)
        assertEquals(11, m.mappings.single().kp.curriculumId)
        assertEquals(listOf("GET /knowledge/curricula", "PUT /knowledge/curricula/selection", "GET /knowledge/points/5/mappings"), seen)
    }

    @Test
    fun joinSendsConsentAndErrorCodeSurfaces() = runTest {
        var body = ""
        val ok = MockEngine { req ->
            body = req.body.toString()
            respond("""{"org_id":"o1","class_id":"c1","role":"STUDENT"}""", HttpStatusCode.OK, json)
        }
        assertEquals("c1", api(ok).joinByInvite("ABCD2345", true).classId)

        val fail = MockEngine { respond("""{"code":"CONSENT_REQUIRED","message":"need"}""", HttpStatusCode.BadRequest, json) }
        val e = assertFailsWith<ApiHttpException> { api(fail).joinByInvite("ABCD2345", false) }
        assertEquals("CONSENT_REQUIRED", e.code)
    }

    @Test
    fun leaveAcceptsNoContentAndListsUnwrapItems() = runTest {
        val engine = MockEngine { req ->
            when {
                req.method == HttpMethod.Post -> respond("", HttpStatusCode.NoContent)
                req.url.encodedPath == "/me/assignments" -> respond("""{"items":[{"id":"a1","title":"t","students":[{"practice_set_id":"p1","status":"ASSIGNED"}]}]}""", headers = json)
                else -> respond("""{"items":[{"id":"c1","name":"一班","my_role":"STUDENT","extra":1}]}""", headers = json)
            }
        }
        val c = api(engine)
        c.leaveClass("c1")
        assertEquals("一班", c.myClasses().single().name)
        assertEquals("p1", c.myAssignments().single().students.single().practiceSetId)
    }
}
