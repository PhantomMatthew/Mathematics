package com.mathmistake.shared.net
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

import com.mathmistake.shared.auth.TokenStore
import com.mathmistake.shared.currentEpochSec
import com.mathmistake.shared.defaultBaseUrl
import com.mathmistake.shared.model.ApiError
import com.mathmistake.shared.model.Assignment
import com.mathmistake.shared.model.ArchivedParam
import com.mathmistake.shared.model.BatchAction
import com.mathmistake.shared.model.CreateTagRequest
import com.mathmistake.shared.model.DeleteTagResponse
import com.mathmistake.shared.model.MistakeBatchRequest
import com.mathmistake.shared.model.MistakeBatchResponse
import com.mathmistake.shared.model.MistakePage
import com.mathmistake.shared.model.Tag
import com.mathmistake.shared.model.TagList
import com.mathmistake.shared.model.UpdateTagRequest
import com.mathmistake.shared.model.wire
import com.mathmistake.shared.model.NotificationPreferences
import com.mathmistake.shared.model.NotificationPreferencesRequest
import com.mathmistake.shared.model.NudgeResult
import com.mathmistake.shared.model.AssignmentList
import com.mathmistake.shared.model.ClassList
import com.mathmistake.shared.model.ClassMember
import com.mathmistake.shared.model.ClassStats
import com.mathmistake.shared.model.ConsentRequest
import com.mathmistake.shared.model.CreateAssignmentRequest
import com.mathmistake.shared.model.CreateClassRequest
import com.mathmistake.shared.model.CreateInviteRequest
import com.mathmistake.shared.model.CreateOrgRequest
import com.mathmistake.shared.model.CurriculaResponse
import com.mathmistake.shared.model.CurriculumSelection
import com.mathmistake.shared.model.CurriculumSelectionsResponse
import com.mathmistake.shared.model.Invite
import com.mathmistake.shared.model.InviteList
import com.mathmistake.shared.model.InvitePreview
import com.mathmistake.shared.model.JoinInviteRequest
import com.mathmistake.shared.model.JoinResult
import com.mathmistake.shared.model.KpMappingsResponse
import com.mathmistake.shared.model.MemberList
import com.mathmistake.shared.model.Org
import com.mathmistake.shared.model.OrgList
import com.mathmistake.shared.model.SchoolClass
import com.mathmistake.shared.model.SetCurriculumSelectionRequest
import com.mathmistake.shared.model.ConfirmOcrRequest
import com.mathmistake.shared.model.CreateExportRequest
import com.mathmistake.shared.model.CreateExportResponse
import com.mathmistake.shared.model.CreatePracticeSetRequest
import com.mathmistake.shared.model.CreatePracticeSetResponse
import com.mathmistake.shared.model.ExportJob
import com.mathmistake.shared.model.ExportJobPage
import com.mathmistake.shared.model.KnowledgeDiagnosis
import com.mathmistake.shared.model.KnowledgeLineage
import com.mathmistake.shared.model.KnowledgePointDetail
import com.mathmistake.shared.model.LoginRequest
import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.model.MistakeContent
import com.mathmistake.shared.model.Mutation
import com.mathmistake.shared.model.PracticeAnswer
import com.mathmistake.shared.model.PracticeProblemReport
import com.mathmistake.shared.model.PracticeReportCategory
import com.mathmistake.shared.model.PracticeSetDetail
import com.mathmistake.shared.model.PracticeSetPage
import com.mathmistake.shared.model.PracticeSetResult
import com.mathmistake.shared.model.PullResponse
import com.mathmistake.shared.model.PushRequest
import com.mathmistake.shared.model.PushResponse
import com.mathmistake.shared.model.PushPlatform
import com.mathmistake.shared.model.PushTokenRequest
import com.mathmistake.shared.model.RefreshRequest
import com.mathmistake.shared.model.StsRequest
import com.mathmistake.shared.model.StsResponse
import com.mathmistake.shared.model.StatsOverview
import com.mathmistake.shared.model.SubmitAnswersRequest
import com.mathmistake.shared.model.SubmitAnswersResponse
import com.mathmistake.shared.model.SyncScopes
import com.mathmistake.shared.model.TodayQueue
import com.mathmistake.shared.model.TokenPair
import com.mathmistake.shared.model.TrendPoint
import com.mathmistake.shared.model.TrendResponse
import com.mathmistake.shared.model.User
import com.mathmistake.shared.model.WeaknessItem
import com.mathmistake.shared.model.WeaknessResponse
import com.mathmistake.shared.sync.SyncApi
import io.ktor.client.HttpClient
import io.ktor.client.call.body
import io.ktor.client.engine.HttpClientEngine
import io.ktor.client.plugins.HttpTimeout
import io.ktor.client.plugins.contentnegotiation.ContentNegotiation
import io.ktor.client.plugins.onUpload
import io.ktor.client.plugins.timeout
import io.ktor.client.request.HttpRequestBuilder
import io.ktor.client.request.delete
import io.ktor.client.request.get
import io.ktor.client.request.header
import io.ktor.client.request.patch
import io.ktor.client.request.parameter
import io.ktor.client.request.post
import io.ktor.client.request.put
import io.ktor.client.request.setBody
import io.ktor.client.statement.HttpResponse
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.http.Url
import io.ktor.http.contentType
import io.ktor.http.isSuccess
import io.ktor.serialization.kotlinx.json.json
import io.ktor.util.decodeBase64String
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import kotlin.random.Random

/** HTTP 410 + CURSOR_EXPIRED（协议 §8.2）：游标早于服务端保留窗口，需全量重建。 */
class CursorExpiredException(val scope: String, val minAvailableSeq: Long) :
    Exception("CURSOR_EXPIRED scope=$scope min_available_seq=$minAvailableSeq")

/** 非 2xx 响应（重试/退避已在 ApiClient 内处理，协议 §12；上层按 code 分支）。 */
class ApiHttpException(val status: Int, val code: String, message: String, val retryAfterS: Long? = null) :
    Exception("HTTP $status $code: $message")

/**
 * HTTP 409 + ACCOUNT_COOLING：已注销号码在冷静期（15 天）内登录，需用户确认恢复。
 * 此时验证码未被消费，同一验证码可带 confirm_restore=true 立即重试；
 * 超期已注销号码登录为自动注册新账号（不返回本错误，客户端无感知）。
 */
class AccountCoolingException(message: String) : Exception(message)

/**
 * M4：非预签名 STS 直传目标 host 不在白名单（网关域 + 配置的对象存储域），
 * 拒绝附 Bearer——防 token 随绝对 URL 外发到第三方域。
 */
class StsUploadHostNotAllowedException(host: String) :
    Exception("STS upload host not in allowlist: $host")

/**
 * REST 客户端（openapi.yaml），Bearer JWT 鉴权。
 * baseUrl 平台相关：Android 模拟器 http://10.0.2.2:9080，桌面 http://localhost:9080。
 *
 * 协议语义落点：
 * - 401 TOKEN_EXPIRED：自动 /auth/refresh 后原请求重试一次；refresh 轮换（新 refresh_token 落库，§11）
 * - 429 RATE_LIMITED：按 Retry-After 退避（§12）
 * - 5xx：指数退避 1s→2s→…→max 5min，抖动 ±20%（§12）
 * - catalog 域：version= 游标参数 + ETag/If-None-Match 缓存（§5.3）
 */
class ApiClient(
    private val baseUrl: String = defaultBaseUrl,
    val deviceId: String,
    private val tokenStore: TokenStore? = null,
    engine: HttpClientEngine? = null, // 单测注入 MockEngine
    private val sleeper: suspend (Long) -> Unit = { delay(it) }, // 单测注入虚拟时间
    private val maxRetries: Int = 5,
    private val etagStore: ETagStore = InMemoryETagStore(), // 默认内存实现，保持既有单测兼容
    /** M4：STS 直传允许附 Bearer 的 host 白名单（网关 baseUrl 的 host 恒在内，此处为额外对象存储域）。 */
    private val allowedUploadHosts: Set<String> = emptySet(),
) : SyncApi {

    private val json = Json {
        ignoreUnknownKeys = true // 协议 §10：旧客户端忽略未知字段
        explicitNulls = false
        encodeDefaults = true // 请求体编码默认字段（如 confirm-ocr 的 accepted=true），协议 §4.1 全量字段语义
    }

    private val client = (engine?.let { HttpClient(it) { configure() } } ?: HttpClient { configure() })

    private fun io.ktor.client.HttpClientConfig<*>.configure() {
        install(ContentNegotiation) { json(json) }
        // 显式超时：默认请求 30s 封顶（连接 10s）；STS 直传大图上单独放宽（见 uploadToSts）
        install(HttpTimeout) {
            requestTimeoutMillis = REQUEST_TIMEOUT_MS
            connectTimeoutMillis = CONNECT_TIMEOUT_MS
            socketTimeoutMillis = REQUEST_TIMEOUT_MS
        }
        expectSuccess = false // 逐状态码处理（协议 §12）
    }

    val notebookEnvironment: String get() = baseUrl
    suspend fun notebookImage(reference:String,expectedScope:String):ByteArray {
        val key=reference.removePrefix("/uploads/dev/")
        require(Regex("[A-Za-z0-9_-]+/[A-Za-z0-9_./-]+").matches(key) && !key.contains(".."))
        val response=authed(retries=0,retry429=false){ token ->
            check("$baseUrl|${notebookAccount(token)}"==expectedScope) {"账号或环境已改变"}
            if (key.startsWith("content/")) {
                client.get("$baseUrl/knowledge/content/images") {
                    syncHeaders(token)
                    parameter("key", key)
                }
            } else {
                client.get("$baseUrl/uploads/dev/$key"){syncHeaders(token)}
            }
        }
        check(response.status.isSuccess()) {"受保护原图不可用"}
        val bytes:ByteArray=response.body()
        require(bytes.size<=8*1024*1024) {"原图过大"}
        return bytes
    }
    fun notebookAccount(token: String?): String? = runCatching {
        val payload = token!!.split('.')[1].replace('-', '+').replace('_', '/')
        val padded = payload + "=".repeat((4 - payload.length % 4) % 4)
        ((json.parseToJsonElement(padded.decodeBase64String()) as JsonObject)["sub"] as? JsonPrimitive)?.content
            ?.takeIf { it.matches(Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")) }
    }.getOrNull()
    suspend fun notebookRequest(path: String, method: String = "GET", body: JsonElement? = null, expectedScope: String? = null): JsonObject {
        require(path.startsWith("/") && !path.startsWith("//")) { "Invalid notebook route" }
        val response = authed(retries = 0, retry429 = false) { token ->
            if (expectedScope != null) {
                check("$baseUrl|${notebookAccount(token)}" == expectedScope) { "账号已改变；旧草稿不会发送" }
            }
            when (method) {
                "POST" -> client.post("$baseUrl$path") { syncHeaders(token); if (body != null) setBody(body) }
                "PUT" -> client.put("$baseUrl$path") { syncHeaders(token); if (body != null) setBody(body) }
                "DELETE" -> client.delete("$baseUrl$path") { syncHeaders(token); if (body != null) setBody(body) }
                else -> client.get("$baseUrl$path") { syncHeaders(token) }
            }
        }
        if (response.status == HttpStatusCode.NoContent) return JsonObject(emptyMap())
        return response.requireOk()
    }

    // ---------- 令牌状态 ----------

    @Volatile
    private var cachedTokens: TokenPair? = null
    private val refreshMutex = Mutex()

    /**
     * catalog ETag 缓存（§5.3）：进程内缓存 + ETagStore 持久化，
     * 重启后首个 catalog pull 即可带 If-None-Match（不再等首个 200 重建）。
     */
    @Volatile
    private var catalogEtag: String? = null
    @Volatile
    private var etagLoaded = false

    private suspend fun catalogEtag(): String? {
        if (!etagLoaded) {
            catalogEtag = etagStore.loadCatalogEtag()
            etagLoaded = true
        }
        return catalogEtag
    }

    private suspend fun accessToken(): String? {
        cachedTokens?.let { return it.accessToken }
        val stored = tokenStore?.load() ?: return null
        cachedTokens = stored
        return stored.accessToken
    }

    /** 落库时打上本地保存时间（saved_at_epoch_s），供启动登录态判定 access token 有效性。 */
    private suspend fun saveTokens(tokens: TokenPair): TokenPair {
        val stamped = tokens.copy(savedAtEpochSec = currentEpochSec())
        cachedTokens = stamped
        tokenStore?.save(stamped) // 轮换语义：新 refresh_token 一并落库
        return stamped
    }

    /** /auth/refresh；成功保存新令牌对并返回 true。401 视为会话失效，清空本地令牌。 */
    private suspend fun refreshTokens(): Boolean {
        val store = tokenStore ?: return false
        val refreshToken = (cachedTokens ?: store.load())?.refreshToken ?: return false
        return refreshMutex.withLock {
            // 等待期间可能已有其他协程刷新成功：refresh_token 已轮换则直接用新令牌
            val current = cachedTokens ?: store.load()
            if (current != null && current.refreshToken != refreshToken) return@withLock true
            val resp = client.post("$baseUrl/auth/refresh") {
                syncHeaders(null)
                setBody(RefreshRequest(refreshToken))
            }
            if (resp.status.isSuccess()) {
                saveTokens(resp.body())
                true
            } else {
                if (resp.status == HttpStatusCode.Unauthorized) {
                    cachedTokens = null
                    store.clear()
                }
                false
            }
        }
    }

    // ---------- 请求执行（§12 错误码处理） ----------

    private fun HttpRequestBuilder.syncHeaders(accessToken: String?) {
        header("X-Protocol-Version", "1")
        header("X-Device-Id", deviceId)
        accessToken?.let { header(HttpHeaders.Authorization, "Bearer $it") }
        contentType(ContentType.Application.Json)
    }

    /**
     * 429 按 Retry-After、5xx 指数退避（1s 起步，封顶 5min，抖动 ±20%，§12）。
     * retries 允许调用方收紧重试预算（见 NON_IDEMPOTENT_MAX_RETRIES）。
     */
    private suspend fun executeWithBackoff(
        retries: Int = maxRetries,
        retry429: Boolean = true,
        request: suspend (String?) -> HttpResponse,
    ): HttpResponse {
        var backoffMs = BASE_BACKOFF_MS
        repeat(retries) {
            val resp = request(accessToken())
            val status = resp.status.value
            val retry = when {
                status == 429 && !retry429 -> false
                status == 429 -> {
                    val retryAfterMs = resp.headers[HttpHeaders.RetryAfter]?.toLongOrNull()?.times(1000)
                    sleeper(retryAfterMs ?: jittered(backoffMs))
                    true
                }
                status in 500..599 -> {
                    sleeper(jittered(backoffMs))
                    true
                }
                else -> false
            }
            if (!retry) return resp
            backoffMs = (backoffMs * 2).coerceAtMost(MAX_BACKOFF_MS)
        }
        return request(accessToken())
    }

    /** 401 时刷新令牌后整链重试一次（§12 TOKEN_EXPIRED）。 */
    private suspend fun authed(
        retries: Int = maxRetries,
        retry429: Boolean = true,
        request: suspend (String?) -> HttpResponse,
    ): HttpResponse {
        var resp = executeWithBackoff(retries, retry429, request)
        if (resp.status.value == 401 && refreshTokens()) {
            resp = executeWithBackoff(retries, retry429, request)
        }
        return resp
    }

    private fun jittered(base: Long): Long =
        (base * (0.8 + Random.nextDouble() * 0.4)).toLong().coerceAtLeast(1)

    private suspend inline fun <reified T> HttpResponse.requireOk(): T {
        if (status.isSuccess()) return body()
        val err = runCatching { body<ApiError>() }.getOrDefault(ApiError(message = "unexpected response"))
        throw ApiHttpException(status.value, err.code, err.message, retryAfterOf(err))
    }

    /** 错误体 retry_after_s 优先，缺省回退 Retry-After 头（秒）。 */
    private fun HttpResponse.retryAfterOf(err: ApiError): Long? =
        err.retryAfterS ?: headers[HttpHeaders.RetryAfter]?.toLongOrNull()

    /** 仅校验 2xx（无响应体场景，如对象存储直传 PUT）。 */
    private suspend fun HttpResponse.requireOkEmpty() {
        if (status.isSuccess()) return
        val err = runCatching { body<ApiError>() }.getOrDefault(ApiError(message = "unexpected response"))
        throw ApiHttpException(status.value, err.code, err.message, retryAfterOf(err))
    }

    // ========== auth / users ==========

    /**
     * 在线登录（POST /auth/login）。
     * confirmRestore=true 用于注销冷静期确认恢复（同一验证码重试，409 时验证码未消费）；
     * 409 + ACCOUNT_COOLING 映射为 AccountCoolingException（message 原文供弹窗展示）。
     */
    suspend fun login(phone: String, code: String, confirmRestore: Boolean = false): TokenPair {
        val resp = authed {
            client.post("$baseUrl/auth/login") {
                syncHeaders(it)
                setBody(
                    LoginRequest(
                        phone = phone,
                        code = code,
                        deviceId = deviceId,
                        confirmRestore = confirmRestore,
                    ),
                )
            }
        }
        if (resp.status == HttpStatusCode.Conflict) {
            val err = runCatching { resp.body<ApiError>() }.getOrDefault(ApiError(message = "unexpected response"))
            if (err.code == CODE_ACCOUNT_COOLING) throw AccountCoolingException(err.message)
            throw ApiHttpException(resp.status.value, err.code, err.message)
        }
        return saveTokens(resp.requireOk())
    }

    suspend fun previewLearnerHandoff(code: String): JsonObject {
        return client.post("$baseUrl/auth/learner/handoff/preview") {
            syncHeaders(null)
            setBody(buildJsonObject { put("code", code.trim()) })
        }.requireOk()
    }
    suspend fun learnerLogin(credentials: JsonObject): TokenPair {
        val route = if (credentials.containsKey("new_password")) "recovery"
            else if (credentials.containsKey("code")) "handoff/accept" else "login"
        val response = client.post("$baseUrl/auth/learner/$route") {
            syncHeaders(null)
            setBody(buildJsonObject {
                credentials.forEach { (k, v) -> put(k, v) }
                put("device_id", deviceId)
            })
        }
        return saveTokens(response.requireOk())
    }

    suspend fun refresh(refreshToken: String): TokenPair {
        val tokens: TokenPair = executeWithBackoff {
            client.post("$baseUrl/auth/refresh") {
                syncHeaders(it)
                setBody(RefreshRequest(refreshToken))
            }
        }.requireOk()
        return saveTokens(tokens)
    }

    /** 登出：尽力吊销 refresh_token（§11），无论在线与否都清空本地令牌。 */
    suspend fun logout() {
        runCatching {
            authed { client.post("$baseUrl/auth/logout") { syncHeaders(it) } }
        }
        clearLocalCredentials()
    }

    suspend fun deleteAccount() {
        // Do not let a failed refresh clear credentials before deletion is confirmed.
        executeWithBackoff(retries = 0) {
            client.delete("$baseUrl/users/me") { syncHeaders(it) }
        }.requireOkEmpty()
    }

    suspend fun clearLocalCredentials() {
        cachedTokens = null
        tokenStore?.clear()
    }

    suspend fun me(): User = authed { client.get("$baseUrl/users/me") { syncHeaders(it) } }.requireOk()

    /** PATCH /users/me 请求体：显式 @Serializable（explicitNulls=false，null 字段不编码即不修改）。 */
    @kotlinx.serialization.Serializable
    private data class UpdateMeRequest(
        val nickname: String? = null,
        val grade: Int? = null,
        /** 头像对象 key；"" = 清除头像。不再发送已废弃的 avatar_url（服务端 400 AVATAR_URL_DEPRECATED）。 */
        @kotlinx.serialization.SerialName("avatar_key") val avatarKey: String? = null,
    )

    suspend fun updateMe(nickname: String? = null, grade: Int? = null, avatarKey: String? = null): User =
        authed {
            client.patch("$baseUrl/users/me") {
                syncHeaders(it)
                setBody(UpdateMeRequest(nickname = nickname, grade = grade, avatarKey = avatarKey))
            }
        }.requireOk()

    // ========== mistakes ==========

    /** 浏览、题干/解析搜索与组合筛选均直读本地库（§9.3）；以下 REST 方法仅供在线时直接调用，不替代同步路径。 */

    /** GET /mistakes：q ≤50 字符、tag_ids ≤10（AND）、created_from/to（RFC3339，[from,to)）、archived。 */
    suspend fun listMistakes(
        q: String? = null,
        tagIds: List<String> = emptyList(),
        createdFrom: String? = null,
        createdTo: String? = null,
        archived: ArchivedParam? = null,
        cursor: String? = null,
        limit: Int? = null,
    ): MistakePage = authed {
        client.get("$baseUrl/mistakes") {
            syncHeaders(it)
            q?.let { v -> parameter("q", v) }
            if (tagIds.isNotEmpty()) parameter("tag_ids", tagIds.joinToString(","))
            createdFrom?.let { v -> parameter("created_from", v) }
            createdTo?.let { v -> parameter("created_to", v) }
            archived?.let { v -> parameter("archived", v.wire) }
            cursor?.let { v -> parameter("cursor", v) }
            limit?.let { v -> parameter("limit", v) }
        }
    }.requireOk()

    suspend fun listTags(): TagList = authed { client.get("$baseUrl/tags") { syncHeaders(it) } }.requireOk()

    /** 201；409 TAG_NAME_DUPLICATE / TAG_LIMIT_EXCEEDED、400 TAG_NAME_INVALID 以 [ApiHttpException] 抛出。 */
    suspend fun createTag(request: CreateTagRequest): Tag =
        authed { client.post("$baseUrl/tags") { syncHeaders(it); setBody(request) } }.requireOk()

    /** 403 TAG_READONLY（系统预置）、404 TAG_NOT_FOUND。 */
    suspend fun updateTag(id: String, request: UpdateTagRequest): Tag =
        authed { client.patch("$baseUrl/tags/$id") { syncHeaders(it); setBody(request) } }.requireOk()

    suspend fun deleteTag(id: String): DeleteTagResponse =
        authed { client.delete("$baseUrl/tags/$id") { syncHeaders(it) } }.requireOk()

    /** 幂等；409 TAG_LIMIT_PER_MISTAKE。返回最新错题。 */
    suspend fun addMistakeTag(mistakeId: String, tagId: String): Mistake =
        authed { client.put("$baseUrl/mistakes/$mistakeId/tags/$tagId") { syncHeaders(it) } }.requireOk()

    suspend fun removeMistakeTag(mistakeId: String, tagId: String): Mistake =
        authed { client.delete("$baseUrl/mistakes/$mistakeId/tags/$tagId") { syncHeaders(it) } }.requireOk()

    /** ids 1..100（超出 413 BATCH_TOO_LARGE）；部分成功亦为 200，逐项见 results。 */
    suspend fun batchMistakes(ids: List<String>, action: BatchAction, tagId: String? = null): MistakeBatchResponse =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/mistakes/batch") {
                syncHeaders(it)
                setBody(MistakeBatchRequest(ids = ids, action = action.wire(), tagId = tagId))
            }
        }.requireOk()

    // ========== uploads / OCR 确认（录入链路，ARCHITECTURE.md §5）==========

    /** 申请对象存储直传凭证（POST /uploads/sts；凭证按用户隔离路径，15 分钟有效）。 */
    suspend fun requestSts(purpose: String, fileExt: String): StsResponse =
        authed {
            client.post("$baseUrl/uploads/sts") {
                syncHeaders(it)
                setBody(StsRequest(purpose = purpose, fileExt = fileExt))
            }
        }.requireOk()

    /**
     * STS 直传（openapi.yaml /uploads/sts credential：预签名 PUT）：
     * 绝对 URL（不经网关 baseUrl），Authorization Bearer + Content-Type image/… + 二进制 body；
     * 401 刷新 / 429 / 5xx 退避沿用统一语义（§12）。
     * 非预签名 URL 的 Bearer 仅发往白名单 host（网关域 + allowedUploadHosts），否则抛
     * StsUploadHostNotAllowedException（M4）。
     */
    suspend fun uploadToSts(
        url: String,
        bytes: ByteArray,
        contentType: ContentType,
        onProgress: ((sent: Long, total: Long) -> Unit)? = null,
    ) {
        // S3 预签名 URL（query 自带 X-Amz-Signature）禁止再附 Authorization——
        // MinIO/S3 对「header + query 双鉴权」直接拒绝；dev 网关本地点对点 URL 仍需 Bearer。
        val presigned = url.contains("X-Amz-Signature=")
        if (!presigned) {
            val host = Url(url).host.lowercase()
            val allowed = allowedUploadHosts.map { it.lowercase() }.toSet() + Url(baseUrl).host.lowercase()
            if (host !in allowed) throw StsUploadHostNotAllowedException(host)
        }
        authed { token ->
            client.put(url) {
                header("X-Protocol-Version", "1")
                header("X-Device-Id", deviceId)
                if (!presigned) token?.let { header(HttpHeaders.Authorization, "Bearer $it") }
                contentType(contentType)
                setBody(bytes)
                // 大图直传放宽超时（默认 REQUEST_TIMEOUT_MS 30s 对弱网上传偏紧）
                timeout { requestTimeoutMillis = UPLOAD_TIMEOUT_MS }
                onProgress?.let { cb -> onUpload { sent, total -> cb(sent, total ?: bytes.size.toLong()) } }
            }
        }.requireOkEmpty()
    }

    /**
     * 确认/修正 OCR 识别结果（POST /mistakes/{id}/confirm-ocr，在线动作）：
     * accepted=false 放弃本次识别；确认后 mistake-svc 发事件，review-svc 创建复习计划（§6.1）。
     * 非幂等 POST：重试预算收紧（NON_IDEMPOTENT_MAX_RETRIES），失败交由用户显式重试。
     */
    suspend fun confirmOcr(id: String, content: MistakeContent, kpIds: List<Long>, accepted: Boolean): Mistake =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/mistakes/$id/confirm-ocr") {
                syncHeaders(it)
                setBody(ConfirmOcrRequest(content = content, kpIds = kpIds, accepted = accepted))
            }
        }.requireOk()

    // ========== practice（在线 REST 动作，协议 §7；openapi.yaml /practice/*）==========

    /** 创建套卷（202 受理，异步生成；客户端轮询 GET /practice/sets/{id} 或列表）。
     * 非幂等 POST（服务端无幂等键，重复创建会产生重复套卷）：重试预算收紧。 */
    suspend fun createPracticeSet(request: CreatePracticeSetRequest): CreatePracticeSetResponse =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/practice/sets") {
                syncHeaders(it)
                setBody(request)
            }
        }.requireOk()

    /** 套卷历史列表（CursorPage 分页；status 过滤可选）。 */
    suspend fun listPracticeSets(status: String? = null, cursor: String? = null, limit: Int = 20): PracticeSetPage =
        authed {
            client.get("$baseUrl/practice/sets") {
                syncHeaders(it)
                status?.let { s -> parameter("status", s) }
                cursor?.let { c -> parameter("cursor", c) }
                parameter("limit", limit)
                parameter("include_bank", true)
            }
        }.requireOk()

    /**
     * 答题视图（GET /practice/sets/{id}）：READY/IN_PROGRESS 下题目不含答案/解析。
     * 已知服务端行为：首次 GET 会使 READY→IN_PROGRESS，轮询方必须同时接受两个状态。
     */
    suspend fun getPracticeSet(id: String): PracticeSetDetail =
        authed { client.get("$baseUrl/practice/sets/$id") { syncHeaders(it) } }.requireOk()

    /** 交卷（批量提交作答）：客观题即时判分，主观题进 LLM 判分队列。 */
    suspend fun submitPracticeAnswers(id: String, answers: List<PracticeAnswer>): SubmitAnswersResponse =
        authed {
            client.post("$baseUrl/practice/sets/$id/answers") {
                syncHeaders(it)
                setBody(SubmitAnswersRequest(answers = answers))
            }
        }.requireOk()

    /** 成绩单（含每题对错、完整解答；is_correct=null 表示 LLM 判分中）。 */
    suspend fun getPracticeResult(id: String): PracticeSetResult =
        authed { client.get("$baseUrl/practice/sets/$id/result") { syncHeaders(it) } }.requireOk()

    /** 答错变式题一键转错题（201 Mistake；经 sync 下行到本地复习循环）。
     * 非幂等 POST（服务端按来源幂等兜底）：重试预算收紧。 */
    suspend fun practiceItemToMistake(itemId: String): Mistake =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) { client.post("$baseUrl/practice/items/$itemId/to-mistake") { syncHeaders(it) } }.requireOk()

    suspend fun reportPracticeProblem(problemId: String, reason: String = "", categories: List<String> = listOf("OTHER")) {
        require(problemId.isNotBlank()) { "problemId 不能为空" }
        require(reason.length <= 500) { "举报说明不能超过 500 字" }
        require(categories.isNotEmpty() && categories.all { it in PracticeReportCategory.all }) { "举报类别无效" }
        authed(retries = 0) {
            client.post("$baseUrl/practice/problems/$problemId/report") {
                syncHeaders(it)
                setBody(PracticeProblemReport(reason = reason, categories = categories))
            }
        }.requireOkEmpty()
    }

    // ========== notification（推送设备令牌；幂等注册）==========

    suspend fun registerPushToken(deviceId: String, platform: String, token: String) {
        require(deviceId.isNotBlank() && token.isNotBlank() && platform in PushPlatform.all) { "推送令牌参数无效" }
        authed {
            client.put("$baseUrl/notifications/push-token") {
                syncHeaders(it)
                setBody(PushTokenRequest(deviceId = deviceId, platform = platform, token = token))
            }
        }.requireOkEmpty()
    }

    suspend fun unregisterPushToken(deviceId: String, platform: String) {
        require(deviceId.isNotBlank() && platform in PushPlatform.all) { "推送令牌参数无效" }
        authed {
            client.delete("$baseUrl/notifications/push-token") {
                syncHeaders(it)
                parameter("device_id", deviceId)
                parameter("platform", platform)
            }
        }.requireOkEmpty()
    }

    // ========== export（在线 REST，openapi.yaml export 域；不经本地 SSOT）==========

    /** 创建 PDF 导出任务（202 受理，异步渲染；客户端轮询 GET /exports/{id} 或列表）。
     * 非幂等 POST（服务端无幂等键，重复创建会产生重复导出任务）：重试预算收紧。 */
    suspend fun createExport(request: CreateExportRequest): CreateExportResponse =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/exports") {
                syncHeaders(it)
                setBody(request)
            }
        }.requireOk()

    /** 导出历史（CursorPage 分页）。 */
    suspend fun listExports(cursor: String? = null, limit: Int = 20): ExportJobPage =
        authed {
            client.get("$baseUrl/exports") {
                syncHeaders(it)
                cursor?.let { c -> parameter("cursor", c) }
                parameter("limit", limit)
            }
        }.requireOk()

    /**
     * 导出任务状态与下载地址：DONE 时带 download_url（预签名 GET，1 小时有效）。
     * 下载本身不经本客户端：预签名 URL 免 Bearer（query 自带 X-Amz-Signature，
     * 双鉴权会被 S3 拒），由平台「打开」回调交给系统浏览器/查看器。
     */
    suspend fun getExport(id: String): ExportJob =
        authed { client.get("$baseUrl/exports/$id") { syncHeaders(it) } }.requireOk()

    /**
     * 下载导出 PDF 字节（预签名 GET，免 Bearer——不附 Authorization，双鉴权会被 S3 拒）。
     * 非 2xx 抛 PdfDownloadException（403/410 = 链接过期，由上层刷新链接重试）。
     */
    suspend fun downloadExportPdf(url: String): ByteArray {
        val resp = client.get(url) { timeout { requestTimeoutMillis = DOWNLOAD_TIMEOUT_MS } }
        if (!resp.status.isSuccess()) throw com.mathmistake.shared.export.PdfDownloadException(resp.status.value)
        return resp.body()
    }

    /** 下载头像（预签名 GET，免 Bearer）；过期（403）等非 2xx 抛 PdfDownloadException 由上层刷新资料。 */
    suspend fun downloadImage(url: String): ByteArray = downloadExportPdf(url)

    // ========== knowledge detail（在线权威详情/脉络/诊断）==========

    suspend fun knowledgePoint(id: Long): KnowledgePointDetail =
        authed { client.get("$baseUrl/knowledge/points/$id") { syncHeaders(it) } }.requireOk()

    suspend fun knowledgeLineage(id: Long, direction: String = "both", maxDepth: Int = 6): KnowledgeLineage {
        require(direction in setOf("prereq", "successors", "both")) { "direction 非法" }
        require(maxDepth in 1..6) { "max_depth 须在 1-6" }
        return authed {
            client.get("$baseUrl/knowledge/points/$id/lineage") {
                syncHeaders(it)
                parameter("direction", direction)
                parameter("max_depth", maxDepth)
            }
        }.requireOk()
    }

    suspend fun knowledgeDiagnosis(id: Long): KnowledgeDiagnosis =
        authed { client.get("$baseUrl/knowledge/points/$id/diagnosis") { syncHeaders(it) } }.requireOk()

    // ========== 多教材版本（openapi.yaml /knowledge/curricula*）==========

    suspend fun curricula(): CurriculaResponse =
        authed { client.get("$baseUrl/knowledge/curricula") { syncHeaders(it) } }.requireOk()

    /** curriculumId=0 清除该学科的选择；返回更新后的全部选择。 */
    suspend fun setCurriculumSelection(subjectId: Int, curriculumId: Int): List<CurriculumSelection> =
        authed {
            client.put("$baseUrl/knowledge/curricula/selection") {
                syncHeaders(it)
                setBody(SetCurriculumSelectionRequest(subjectId = subjectId, curriculumId = curriculumId))
            }
        }.requireOk<CurriculumSelectionsResponse>().selections

    suspend fun knowledgeMappings(id: Long): KpMappingsResponse =
        authed { client.get("$baseUrl/knowledge/points/$id/mappings") { syncHeaders(it) } }.requireOk()

    // ========== 班级 / 教师端（org-svc，在线 REST；不进 sync SSOT）==========

    suspend fun createOrg(name: String, orgType: String = "SCHOOL"): Org =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/orgs") { syncHeaders(it); setBody(CreateOrgRequest(name, orgType)) }
        }.requireOk()

    suspend fun myOrgs(): List<Org> =
        authed { client.get("$baseUrl/orgs") { syncHeaders(it) } }.requireOk<OrgList>().items

    suspend fun createClass(orgId: String, name: String, grade: Int?, subjectId: Int?): SchoolClass =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/orgs/$orgId/classes") {
                syncHeaders(it)
                setBody(CreateClassRequest(name = name, grade = grade, subjectId = subjectId))
            }
        }.requireOk()

    suspend fun myClasses(): List<SchoolClass> =
        authed { client.get("$baseUrl/classes") { syncHeaders(it) } }.requireOk<ClassList>().items

    suspend fun classMembers(classId: String): List<ClassMember> =
        authed { client.get("$baseUrl/classes/$classId/members") { syncHeaders(it) } }.requireOk<MemberList>().items

    suspend fun removeClassMember(classId: String, userId: String) {
        authed { client.delete("$baseUrl/classes/$classId/members/$userId") { syncHeaders(it) } }.requireOkEmpty()
    }

    suspend fun leaveClass(classId: String) {
        authed { client.post("$baseUrl/classes/$classId/leave") { syncHeaders(it) } }.requireOkEmpty()
    }

    suspend fun setMistakeDetailConsent(classId: String, share: Boolean): ClassMember =
        authed {
            client.put("$baseUrl/classes/$classId/me/consent") { syncHeaders(it); setBody(ConsentRequest(share)) }
        }.requireOk()

    suspend fun createClassInvite(classId: String, role: String, maxUses: Int?, expiresInHours: Int?): Invite =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/classes/$classId/invites") {
                syncHeaders(it)
                setBody(CreateInviteRequest(role, maxUses, expiresInHours))
            }
        }.requireOk()

    suspend fun classInvites(classId: String): List<Invite> =
        authed { client.get("$baseUrl/classes/$classId/invites") { syncHeaders(it) } }.requireOk<InviteList>().items

    suspend fun createOrgInvite(orgId: String, maxUses: Int?, expiresInHours: Int?): Invite =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/orgs/$orgId/invites") {
                syncHeaders(it)
                setBody(CreateInviteRequest(com.mathmistake.shared.model.OrgRole.TEACHER, maxUses, expiresInHours))
            }
        }.requireOk()

    suspend fun orgInvites(orgId: String): List<Invite> =
        authed { client.get("$baseUrl/orgs/$orgId/invites") { syncHeaders(it) } }.requireOk<InviteList>().items

    suspend fun revokeInvite(inviteId: String): Invite =
        authed { client.delete("$baseUrl/invites/$inviteId") { syncHeaders(it) } }.requireOk()

    /** code 须已经 normalizeInviteCode（仅大写字母/数字），故无需额外 URL 转义。 */
    suspend fun previewInvite(code: String): InvitePreview =
        authed { client.get("$baseUrl/invites/$code") { syncHeaders(it) } }.requireOk()

    suspend fun joinByInvite(code: String, consent: Boolean): JoinResult =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/invites/join") { syncHeaders(it); setBody(JoinInviteRequest(code, consent)) }
        }.requireOk()

    suspend fun classStats(classId: String, days: Int? = null, top: Int? = null): ClassStats =
        authed {
            client.get("$baseUrl/classes/$classId/stats") {
                syncHeaders(it)
                days?.let { d -> parameter("days", d) }
                top?.let { t -> parameter("top", t) }
            }
        }.requireOk()

    suspend fun createAssignment(classId: String, request: CreateAssignmentRequest): Assignment =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/classes/$classId/assignments") { syncHeaders(it); setBody(request) }
        }.requireOk()

    suspend fun classAssignments(classId: String): List<Assignment> =
        authed { client.get("$baseUrl/classes/$classId/assignments") { syncHeaders(it) } }.requireOk<AssignmentList>().items

    suspend fun assignment(id: String): Assignment =
        authed { client.get("$baseUrl/assignments/$id") { syncHeaders(it) } }.requireOk()

    suspend fun redispatchAssignment(id: String): Assignment =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/assignments/$id/redispatch") { syncHeaders(it) }
        }.requireOk()

    /** 撤回作业（教师）：此后不再提醒/汇总，且不可重新派发（409 ASSIGNMENT_WITHDRAWN）。 */
    suspend fun withdrawAssignment(id: String): Assignment =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES) {
            client.post("$baseUrl/assignments/$id/withdraw") { syncHeaders(it) }
        }.requireOk()

    /**
     * 修改截止与提醒（教师）。仅提交被指定的字段：clearDueAt=true 显式发 due_at:null；
     * reminderOffsetsHours 非 null 才发送（[] = 不提醒）。已撤回 409 ASSIGNMENT_WITHDRAWN。
     */
    suspend fun patchAssignment(
        id: String,
        dueAt: String? = null,
        clearDueAt: Boolean = false,
        reminderOffsetsHours: List<Int>? = null,
    ): Assignment {
        val body = kotlinx.serialization.json.buildJsonObject {
            if (clearDueAt) put("due_at", kotlinx.serialization.json.JsonNull)
            else if (dueAt != null) put("due_at", kotlinx.serialization.json.JsonPrimitive(dueAt))
            if (reminderOffsetsHours != null) {
                put(
                    "reminder_offsets_hours",
                    kotlinx.serialization.json.JsonArray(reminderOffsetsHours.map { kotlinx.serialization.json.JsonPrimitive(it) }),
                )
            }
        }
        return authed { client.patch("$baseUrl/assignments/$id") { syncHeaders(it); setBody(body) } }.requireOk()
    }

    /** 一键催交（教师）：notified=0 表示没有未完成的学生；429 NUDGE_TOO_SOON 带 retry_after_s（小时级，不自动等待重试）。 */
    suspend fun nudgeAssignment(id: String): NudgeResult =
        authed(retries = NON_IDEMPOTENT_MAX_RETRIES, retry429 = false) {
            client.post("$baseUrl/assignments/$id/nudge") { syncHeaders(it) }
        }.requireOk()

    suspend fun notificationPreferences(): NotificationPreferences =
        authed { client.get("$baseUrl/notifications/preferences") { syncHeaders(it) } }.requireOk()

    suspend fun updateNotificationPreferences(request: NotificationPreferencesRequest): NotificationPreferences =
        authed { client.put("$baseUrl/notifications/preferences") { syncHeaders(it); setBody(request) } }.requireOk()

    suspend fun myAssignments(): List<Assignment> =
        authed { client.get("$baseUrl/me/assignments") { syncHeaders(it) } }.requireOk<AssignmentList>().items

    // ========== stats（在线 REST；总览为全局口径，学科仅筛选薄弱与趋势）==========

    suspend fun statsOverview(): StatsOverview =
        authed { client.get("$baseUrl/stats/overview") { syncHeaders(it) } }.requireOk()

    suspend fun statsWeakness(subjectId: Int = 0, top: Int = 8): List<WeaknessItem> =
        authed {
            client.get("$baseUrl/stats/weakness") {
                syncHeaders(it)
                parameter("subject_id", subjectId)
                parameter("top", top)
            }
        }.requireOk<WeaknessResponse>().items

    suspend fun statsTrend(range: String, subjectId: Int = 0): List<TrendPoint> =
        authed {
            client.get("$baseUrl/stats/trend") {
                syncHeaders(it)
                parameter("range", range)
                parameter("subject_id", subjectId)
            }
        }.requireOk<TrendResponse>().points

    // ========== review ==========

    /**
     * 今日复习队列（服务端视图）。当前生产路径不打该接口：客户端离线优先，
     * 用本地库按同一算法生成（AppRepository.todayQueue）；本方法仅单测引用，保留作在线对照。
     */
    suspend fun todayQueue(limit: Int = 50): TodayQueue =
        authed {
            client.get("$baseUrl/review/today") {
                syncHeaders(it)
                parameter("limit", limit)
            }
        }.requireOk()

    // ========== sync（SyncApi，协议 §4/§5）==========

    override suspend fun push(scope: String, mutations: List<Mutation>): PushResponse =
        authed {
            client.post("$baseUrl/sync/push") {
                syncHeaders(it)
                setBody(PushRequest(scope = scope, mutations = mutations))
            }
        }.requireOk()

    override suspend fun pull(scope: String, cursor: Long, limit: Int): PullResponse {
        val isCatalog = scope == SyncScopes.CATALOG
        val resp = authed { token ->
            client.get("$baseUrl/sync/pull") {
                syncHeaders(token)
                parameter("scope", scope)
                if (isCatalog) {
                    // §5.3：catalog 游标是全局版本号，参数名 version=，配合 ETag 缓存
                    parameter("version", cursor)
                    catalogEtag()?.let { header(HttpHeaders.IfNoneMatch, it) }
                } else {
                    parameter("cursor", cursor)
                }
                parameter("limit", limit)
            }
        }
        if (isCatalog && resp.status == HttpStatusCode.NotModified) {
            return PullResponse(scope = scope, changes = emptyList(), nextCursor = cursor, hasMore = false)
        }
        if (resp.status == HttpStatusCode.Gone) {
            val err = runCatching { resp.body<ApiError>() }.getOrDefault(ApiError())
            throw CursorExpiredException(scope, err.minAvailableSeq ?: 0)
        }
        if (isCatalog && resp.status.isSuccess()) {
            resp.headers[HttpHeaders.ETag]?.let {
                catalogEtag = it
                etagLoaded = true
                etagStore.saveCatalogEtag(it) // 持久化，重启后首个请求即可带 If-None-Match（§5.3）
            }
        }
        return resp.requireOk()
    }

    /** §8.2 重建：清 ETag（内存 + 持久层），否则 version=0 带旧 If-None-Match 会误中 304。 */
    override suspend fun clearCatalogEtag() {
        catalogEtag = null
        etagLoaded = true // 已清空，无需再从持久层回读
        etagStore.clearCatalogEtag()
    }

    fun close() = client.close()

    private companion object {
        const val BASE_BACKOFF_MS = 1_000L
        const val MAX_BACKOFF_MS = 300_000L // §12：max 5min

        /** 默认请求超时（30s）与连接超时（10s）；STS 直传大图上单独放宽到 UPLOAD_TIMEOUT_MS。 */
        const val REQUEST_TIMEOUT_MS = 30_000L
        const val DOWNLOAD_TIMEOUT_MS = 120_000L
        const val CONNECT_TIMEOUT_MS = 10_000L
        const val UPLOAD_TIMEOUT_MS = 120_000L

        /**
         * 非幂等 POST 的重试预算收紧（最多 2 次退避重试，总退避 ≤ 约 3s+抖动）：
         * createExport / createPracticeSet / confirmOcr / practiceItemToMistake 均为「创建/推进」语义，
         * 服务端幂等覆盖情况：confirm-ocr 与 to-mistake 服务端按实体/来源幂等兜底（重复提交不产生脏数据），
         * createExport / createPracticeSet 未见服务端幂等键——重试可能产生重复任务，故收紧为最多 2 次，
         * 失败交由用户显式重试（UI 有 error 提示），避免静默重复创建。
         */
        const val NON_IDEMPOTENT_MAX_RETRIES = 2

        /** 注销冷静期错误码（409 扁平错误包络，验证码未消费可带 confirm_restore 重试）。 */
        const val CODE_ACCOUNT_COOLING = "ACCOUNT_COOLING"
    }
}
