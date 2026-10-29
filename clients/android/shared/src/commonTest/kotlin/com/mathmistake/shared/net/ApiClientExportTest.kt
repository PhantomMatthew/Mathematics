package com.mathmistake.shared.net

import com.mathmistake.shared.model.CreateExportRequest
import com.mathmistake.shared.model.ExportFilters
import com.mathmistake.shared.model.ExportOptions
import com.mathmistake.shared.model.ExportStatus
import com.mathmistake.shared.model.ExportType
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
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

private fun MockRequestHandleScope.exportJsonResp(
    body: String,
    status: HttpStatusCode = HttpStatusCode.OK,
) = respond(
    body,
    status,
    headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString()),
)

/**
 * ApiClient 导出域单测（MockEngine，openapi.yaml export 域）：
 * 验证各方法的路径 / method / 请求体 / snake_case 与可空字段解析。
 */
class ApiClientExportTest {

    private fun api(engine: MockEngine) =
        ApiClient(baseUrl = "http://test", deviceId = "d1", engine = engine, sleeper = {})

    @Test
    fun createExportPostsBodyAndDecodes202() = runTest {
        var seenPath = ""
        var seenMethod: HttpMethod? = null
        var seenBody = ""
        val engine = MockEngine { req ->
            seenPath = req.url.encodedPath
            seenMethod = req.method
            seenBody = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            exportJsonResp("""{"export_id":"e1","status":"PENDING"}""", HttpStatusCode.Accepted)
        }

        val resp = api(engine).createExport(
            CreateExportRequest(
                type = ExportType.WORKBOOK,
                filters = ExportFilters(subjectId = 1, kpIds = listOf(11, 12), mastery = listOf("UNMASTERED")),
                options = ExportOptions(includeAnswers = true, shuffle = false),
            ),
        )

        assertEquals("/exports", seenPath)
        assertEquals(HttpMethod.Post, seenMethod)
        val body = Json.parseToJsonElement(seenBody).jsonObject
        assertEquals("WORKBOOK", body["type"]!!.jsonPrimitive.content)
        assertEquals(1, body["filters"]!!.jsonObject["subject_id"]!!.jsonPrimitive.int)
        assertEquals(true, body["options"]!!.jsonObject["include_answers"]!!.jsonPrimitive.boolean)
        assertEquals(false, body["options"]!!.jsonObject["shuffle"]!!.jsonPrimitive.boolean)
        assertEquals("e1", resp.exportId)
        assertEquals(ExportStatus.PENDING, resp.status)
    }

    @Test
    fun createExportOmitsNullFilters() = runTest {
        var seenBody = ""
        val engine = MockEngine { req ->
            seenBody = (req.body as OutgoingContent.ByteArrayContent).bytes().decodeToString()
            exportJsonResp("""{"export_id":"e2","status":"PENDING"}""", HttpStatusCode.Accepted)
        }

        api(engine).createExport(CreateExportRequest(type = ExportType.RETEST_PAPER))

        val body = Json.parseToJsonElement(seenBody).jsonObject
        assertEquals("RETEST_PAPER", body["type"]!!.jsonPrimitive.content)
        assertTrue("filters" !in body, "filters=null 应省略（explicitNulls=false）")
        assertTrue("options" !in body, "options=null 应省略")
    }

    @Test
    fun listExportsSendsCursorAndDecodesPage() = runTest {
        var seenUrl = ""
        val engine = MockEngine { req ->
            seenUrl = req.url.toString()
            exportJsonResp(
                """{"items":[{"id":"e1","type":"WORKBOOK","status":"RENDERING",""" +
                    """"download_url":null,"page_count":null,"created_at":"2026-10-11T08:00:00Z"}],""" +
                    """"next_cursor":"c2","has_more":true}""",
            )
        }

        val page = api(engine).listExports(cursor = "c1", limit = 10)

        assertTrue("cursor=c1" in seenUrl, "游标参数：$seenUrl")
        assertTrue("limit=10" in seenUrl, "分页大小参数：$seenUrl")
        val job = page.items.single()
        assertEquals("e1", job.id)
        assertEquals(ExportType.WORKBOOK, job.type)
        assertEquals(ExportStatus.RENDERING, job.status)
        assertNull(job.downloadUrl, "未完成时 download_url 为 null")
        assertNull(job.pageCount)
        assertEquals("c2", page.nextCursor)
        assertTrue(page.hasMore)
    }

    @Test
    fun getExportDecodesDoneWithDownloadUrl() = runTest {
        var seenPath = ""
        var seenMethod: HttpMethod? = null
        val engine = MockEngine { req ->
            seenPath = req.url.encodedPath
            seenMethod = req.method
            exportJsonResp(
                """{"id":"e1","type":"RETEST_PAPER","status":"DONE",""" +
                    """"download_url":"https://oss.test/exports/e1.pdf?X-Amz-Signature=abc",""" +
                    """"page_count":6,"created_at":"2026-10-11T08:00:00Z"}""",
            )
        }

        val job = api(engine).getExport("e1")

        assertEquals("/exports/e1", seenPath)
        assertEquals(HttpMethod.Get, seenMethod)
        assertEquals(ExportStatus.DONE, job.status)
        assertEquals("https://oss.test/exports/e1.pdf?X-Amz-Signature=abc", job.downloadUrl)
        assertEquals(6, job.pageCount)
    }
}
