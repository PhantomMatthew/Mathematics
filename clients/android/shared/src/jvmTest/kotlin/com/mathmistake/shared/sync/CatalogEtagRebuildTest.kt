package com.mathmistake.shared.sync

import com.mathmistake.shared.model.PullResponse
import com.mathmistake.shared.model.SyncScopes
import com.mathmistake.shared.net.ApiClient
import com.mathmistake.shared.net.CursorExpiredException
import com.mathmistake.shared.net.FileETagStore
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.client.request.HttpRequestData
import io.ktor.http.ContentType
import io.ktor.http.Headers
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import java.nio.file.Files
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * C8 回归：catalog 410 重建必须同时清 ETag（内存 + 持久层）。
 * 服务端 304 判断不看 version（handlers_sync.go），若 version=0 的全量重拉
 * 还带旧 If-None-Match，ETag 命中即 304，客户端会把空目录当最新（知识目录永久空白）。
 */
class CatalogEtagRebuildTest {

    private val jsonHeaders = Headers.build {
        append(HttpHeaders.ContentType, ContentType.Application.Json.toString())
    }

    private fun catalogBody(nextCursor: Long, entityId: String, seq: Long) =
        """{"scope":"catalog","changes":[{"sync_seq":$seq,"entity_type":"subject",""" +
            """"entity_id":"$entityId","op":"upsert","payload":{"id":$entityId}}],""" +
            """"next_cursor":$nextCursor,"has_more":false}"""

    @Test
    fun catalogCursorExpiryClearsEtagBeforeRebuildPull() = runTest {
        val etagFile = Files.createTempDirectory("etag-test").toFile().resolve("catalog-etag")
        val etagStore = FileETagStore(etagFile)
        val seen = mutableListOf<HttpRequestData>()
        var etagOnDiskAtRebuild: String? = "unset"
        val engine = MockEngine { req ->
            seen += req
            when (seen.size) {
                1 -> respond(
                    catalogBody(nextCursor = 10, entityId = "1", seq = 10),
                    HttpStatusCode.OK,
                    Headers.build {
                        append(HttpHeaders.ContentType, ContentType.Application.Json.toString())
                        append(HttpHeaders.ETag, "\"catalog-v10\"")
                    },
                )
                2 -> respond(
                    """{"code":"CURSOR_EXPIRED","min_available_seq":0}""",
                    HttpStatusCode.Gone,
                    jsonHeaders,
                )
                else -> {
                    // 重建请求发出前，持久层 ETag 必须已清（此处同步读文件快照取证）
                    etagOnDiskAtRebuild = if (etagFile.isFile) etagFile.readText() else null
                    respond(
                        catalogBody(nextCursor = 20, entityId = "2", seq = 20),
                        HttpStatusCode.OK,
                        Headers.build {
                            append(HttpHeaders.ContentType, ContentType.Application.Json.toString())
                            append(HttpHeaders.ETag, "\"catalog-v20\"")
                        },
                    )
                }
            }
        }
        val api = ApiClient(
            baseUrl = "http://test", deviceId = "d1", engine = engine,
            sleeper = {}, etagStore = etagStore,
        )
        val store = InMemoryLocalStore()
        val sync = SyncEngine(api, store)

        // 首轮：正常增量，拿到 ETag 并持久化
        sync.syncScope(SyncScopes.CATALOG)
        assertEquals(10, store.getCursor(SyncScopes.CATALOG))
        assertEquals("\"catalog-v10\"", etagStore.loadCatalogEtag(), "首轮 200 的 ETag 应持久化（§5.3）")

        // 次轮：cursor 过期（410）→ 清库 + cursor 归 0 + 清 ETag → 全量重拉
        sync.syncScope(SyncScopes.CATALOG)

        assertEquals(3, seen.size)
        assertEquals("\"catalog-v10\"", seen[1].headers[HttpHeaders.IfNoneMatch], "410 前仍用旧 ETag 增量拉取")
        assertNull(seen[2].headers[HttpHeaders.IfNoneMatch], "重建的 version=0 请求不得带旧 If-None-Match")
        assertTrue("version=0" in seen[2].url.toString(), "重建应 version=0 全量重拉：${seen[2].url}")
        assertNull(etagOnDiskAtRebuild, "重建请求发出前持久层 ETag 应已清除")
        assertEquals("\"catalog-v20\"", etagStore.loadCatalogEtag(), "重建后的新 ETag 应重新持久化")
        assertEquals(20, store.getCursor(SyncScopes.CATALOG))
        assertEquals("2", store.entity(SyncScopes.CATALOG, "2")?.entityId)
        assertNull(store.entity(SyncScopes.CATALOG, "1"), "clearScope 后旧实体应已清掉")
    }

    @Test
    fun nonCatalogRebuildKeepsCatalogEtag() = runTest {
        // catalog 是独立 scope：其他 scope 的 410 重建不应波及 catalog ETag
        val api = FakeSyncApi()
        api.pullScript += { _, _ -> throw CursorExpiredException(SyncScopes.USER_DATA, minAvailableSeq = 5) }
        api.pullScript += { s, _ -> PullResponse(s, emptyList(), nextCursor = 5) }
        val store = InMemoryLocalStore()

        SyncEngine(api, store).syncScope(SyncScopes.USER_DATA)

        assertEquals(5, store.getCursor(SyncScopes.USER_DATA))
        assertEquals(0, api.clearCatalogEtagCalls, "非 catalog scope 重建不应清 catalog ETag")
    }
}
