package com.exercitare.shared.repository

import com.exercitare.shared.auth.TokenStore
import com.exercitare.shared.currentEpochSec
import com.exercitare.shared.db.SqlDelightLocalStore
import com.exercitare.shared.knowledge.KnowledgeOverlayStat
import com.exercitare.shared.knowledge.SubjectTree
import com.exercitare.shared.knowledge.buildForest
import com.exercitare.shared.textbook.TextbookLibraries
import com.exercitare.shared.knowledge.overlayStats
import com.exercitare.shared.model.Assignment
import com.exercitare.shared.model.NotificationPreferences
import com.exercitare.shared.model.NotificationPreferencesRequest
import com.exercitare.shared.model.NudgeResult
import com.exercitare.shared.model.ClassMember
import com.exercitare.shared.model.ClassStats
import com.exercitare.shared.model.CreateAssignmentRequest
import com.exercitare.shared.model.CurriculaResponse
import com.exercitare.shared.model.CurriculumSelection
import com.exercitare.shared.model.Invite
import com.exercitare.shared.model.InvitePreview
import com.exercitare.shared.model.JoinResult
import com.exercitare.shared.model.KpMappingsResponse
import com.exercitare.shared.model.Org
import com.exercitare.shared.model.SchoolClass
import com.exercitare.shared.model.User
import com.exercitare.shared.model.CreateExportRequest
import com.exercitare.shared.model.CreateExportResponse
import com.exercitare.shared.model.CreatePracticeSetRequest
import com.exercitare.shared.model.CreatePracticeSetResponse
import com.exercitare.shared.model.ExportJob
import com.exercitare.shared.model.ExportJobPage
import com.exercitare.shared.model.KnowledgeDiagnosis
import com.exercitare.shared.model.KnowledgeEdge
import com.exercitare.shared.model.KnowledgeLineage
import com.exercitare.shared.model.KnowledgePointDetail
import com.exercitare.shared.model.Mistake
import com.exercitare.shared.model.MistakeContent
import com.exercitare.shared.model.PracticeAnswer
import com.exercitare.shared.model.PracticeSetDetail
import com.exercitare.shared.model.PracticeSetPage
import com.exercitare.shared.model.PracticeSetResult
import com.exercitare.shared.model.StatsSnapshot
import com.exercitare.shared.model.Subject
import com.exercitare.shared.model.SubmitAnswersResponse
import com.exercitare.shared.model.SyncScopes
import com.exercitare.shared.model.Tag
import com.exercitare.shared.model.BATCH_MAX_IDS
import com.exercitare.shared.model.BatchAction
import com.exercitare.shared.model.BatchItemResult
import com.exercitare.shared.model.BatchItemStatus
import com.exercitare.shared.model.BatchResult
import com.exercitare.shared.ui.TagLimits
import com.exercitare.shared.ui.TagRuleException
import com.exercitare.shared.ui.normalizeTagName
import com.exercitare.shared.ui.requireCanCreateTag
import com.exercitare.shared.ui.requireTagCountPerMistake
import com.exercitare.shared.model.TodayQueue
import com.exercitare.shared.model.TokenPair
import com.exercitare.shared.net.ApiClient
import com.exercitare.shared.review.Grade
import com.exercitare.shared.review.ReviewState
import com.exercitare.shared.sync.SyncScheduler
import com.exercitare.shared.time.UtcTime
import com.exercitare.shared.net.ApiHttpException
import com.exercitare.shared.profile.AVATAR_MAX_BYTES
import io.ktor.http.ContentType
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope

/**
 * UI 状态层的数据门面（本地 SQLite 为 SSOT，协议 §1；对齐 iOS LiveServices 语义）。
 *
 * 读路径全部直读本地库（离线可用，§9.3），不再每次打 REST：
 * - 错题列表：本地 mistakes 表（§9.3）
 * - 今日复习队列：本地生成——到期 review_plans JOIN mistakes（算法与服务端一致）
 *
 * 写路径离线优先（§9.2）：评分经 ReviewEngine 本地即时计算回写 + review_logs 入
 * PENDING 队列，SyncScheduler 30s 防抖上行（§9.1），服务端权威结果随 sync 下行覆盖（§6.1）。
 *
 * 登录/刷新为在线动作，仍直连 ApiClient；登录成功/会话恢复后立即触发一轮 sync。
 * 登出为在线吊销 + 本地清场（见 logout）。
 */
class AppRepository(
    private val api: ApiClient,
    private val store: SqlDelightLocalStore,
    private val scheduler: SyncScheduler,
    private val tokenStore: TokenStore,
    private val nowEpochSec: () -> Long = { currentEpochSec() },
    private val beforeLogout: suspend () -> Unit = {},
) {
    val installationDeviceId get() = api.deviceId
    suspend fun notebookScope(): String? = tokenStore.load()?.let { tokens ->
        (tokens.user?.id ?: api.notebookAccount(tokens.accessToken))?.let { "${api.notebookEnvironment}|$it" }
    }
    suspend fun uploadLearningImage(bytes: ByteArray, extension: String, scope: String): String {
        check(notebookScope() == scope) { "账号已改变" }
        val ext = if (extension == "jpeg") "jpg" else extension
        require(ext in listOf("jpg", "png", "webp", "heic") && bytes.isNotEmpty() && bytes.size <= 5 * 1024 * 1024) {
            "请选择 ≤5 MB 的 JPG / PNG / WebP / HEIC 图片"
        }
        val sts = api.requestSts(purpose = "mistake_image", fileExt = ext)
        check(notebookScope() == scope) { "账号已改变" }
        api.uploadToSts(sts.credential.url, bytes, imageContentType(ext))
        check(notebookScope() == scope) { "账号已改变" }
        return sts.objectKey
    }
    suspend fun notebookRequest(
        path: String, method: String = "GET", body: kotlinx.serialization.json.JsonElement? = null,
        expectedScope: String? = null,
    ): kotlinx.serialization.json.JsonObject = api.notebookRequest(path, method, body, expectedScope)
    suspend fun notebookImage(reference:String,identity:String):ByteArray {
        check(notebookScope()==identity) {"账号或环境已改变"}
        val bytes=api.notebookImage(reference,identity)
        check(notebookScope()==identity) {"账号或环境已改变"}
        return bytes
    }

    /**
     * 启动登录态恢复（对齐 iOS AppEnvironment.live）：
     * tokenStore 中 access token 仍有效 → 返回令牌对并立即触发一轮同步（§9.1）；
     * access 过期 → 先尝试 /auth/refresh 换新令牌（成功同样触发同步）；
     * 无 token / refresh 失败（离线、refresh 被吊销等）→ 返回 null，由 UI 进登录页。
     */
    suspend fun restoreSession(): TokenPair? {
        val tokens = tokenStore.load() ?: return null
        if (!tokens.isAccessValid(nowEpochSec())) {
            val refreshed = runCatching { api.refresh(tokens.refreshToken) }.getOrNull() ?: return null
            scheduler.onAppStart()
            return refreshed
        }
        scheduler.onAppStart()
        return tokens
    }

    /**
     * 在线登录（POST /auth/login），成功后立即触发一轮同步（§9.1）。
     * confirmRestore=true 为注销冷静期确认恢复（同一验证码重试）；409 ACCOUNT_COOLING
     * 由 ApiClient 抛 AccountCoolingException 透传给 UI 弹窗。
     */
    suspend fun login(phone: String, code: String, confirmRestore: Boolean = false): TokenPair {
        val tokens = api.login(phone, code, confirmRestore)
        scheduler.onAppStart()
        return tokens
    }
    suspend fun previewLearnerHandoff(code: String) = api.previewLearnerHandoff(code)
    suspend fun learnerLogin(credentials: kotlinx.serialization.json.JsonObject): TokenPair {
        val pair = api.learnerLogin(credentials)
        scheduler.onAppStart()
        return pair
    }

    /**
     * 登出清场（尽力清理：单项失败不中断其余，由 AppState 兜底跳登录页）：
     * 0. 取消并等待旧同步，防止迟到的远端响应在清库后回写。
     * 1. 先注销推送令牌，再在线吊销 refresh_token + 清本地令牌（ApiClient 内部已尽力，离线也清本地）
     * 2. 清全部 sync scope（clearScope：实体表 + mutation 队列 + 游标归零）
     * 3. 清冲突快照（clearScope 按 §8.3 不含快照，换账号必须全清，防跨号找回）
     * 4. 清 catalog ETag（否则新账号首个 catalog pull 带旧 If-None-Match 误中 304，§5.3）
     * 同设备换账号不得看到旧账号数据，旧账号 PENDING mutation 也不得带新 token 上行。
     */
    suspend fun logout() {
        scheduler.stopAndJoin()
        runCatching { beforeLogout() }
        runCatching { api.logout() }
        clearLocalSession()
    }

    suspend fun profile(): User = api.me()

    suspend fun updateProfile(nickname: String, grade: Int): User = api.updateMe(nickname = nickname, grade = grade)

    /** 头像直传：申请 avatar STS → PUT（用返回的 content_type）→ PATCH avatar_key。bytes 须已压缩为 ≤1MB 的 jpeg/png/webp。 */
    suspend fun uploadAvatar(bytes: ByteArray, fileExt: String, onProgress: (Long, Long) -> Unit): User {
        val sts = api.requestSts(purpose = "avatar", fileExt = fileExt)
        val limit = sts.maxBytes ?: AVATAR_MAX_BYTES
        if (bytes.size > limit) throw ApiHttpException(400, "AVATAR_TOO_LARGE", "avatar exceeds $limit bytes")
        val type = sts.contentType?.takeIf { it.isNotBlank() }?.let { runCatching { ContentType.parse(it) }.getOrNull() }
            ?: imageContentType(fileExt)
        api.uploadToSts(sts.credential.url, bytes, type, onProgress)
        return api.updateMe(avatarKey = sts.objectKey)
    }

    /** 清除头像（avatar_key = ""）。 */
    suspend fun clearAvatar(): User = api.updateMe(avatarKey = "")

    suspend fun downloadAvatar(url: String): ByteArray = api.downloadImage(url)

    /** 撤回作业（教师）。 */
    suspend fun withdrawAssignment(id: String): Assignment = api.withdrawAssignment(id)

    suspend fun patchAssignment(
        id: String,
        dueAt: String? = null,
        clearDueAt: Boolean = false,
        reminderOffsetsHours: List<Int>? = null,
    ): Assignment = api.patchAssignment(id, dueAt, clearDueAt, reminderOffsetsHours)

    suspend fun nudgeAssignment(id: String): NudgeResult = api.nudgeAssignment(id)

    suspend fun notificationPreferences(): NotificationPreferences = api.notificationPreferences()

    suspend fun updateNotificationPreferences(request: NotificationPreferencesRequest): NotificationPreferences =
        api.updateNotificationPreferences(request)

    suspend fun deleteAccount() {
        api.deleteAccount()
        scheduler.stopAndJoin()
        runCatching { api.clearLocalCredentials() }
        clearLocalSession()
    }

    private suspend fun clearLocalSession() {
        notebookScope()?.let { runCatching { TextbookLibraries.delete(it) } }
        for (scope in SyncScopes.ALL) runCatching { store.clearScope(scope) }
        runCatching { store.clearAllSnapshots() }
        runCatching { api.clearCatalogEtag() }
        curriculumSelection = emptyMap()
    }

    /** 错题列表：直读本地库（§9.3 断网可用），不再打 GET /mistakes。 */
    suspend fun mistakes(): List<Mistake> = store.fetchMistakes()

    /** 立即触发一轮同步（§9.1；进行中重叠触发自动跳过）。 */
    fun syncNow() = scheduler.syncNow()

    /** 死信可见性（§9.2）：各 scope 的 DEAD mutation 计数，直读本地库。 */
    fun deadMutationCounts(): Map<String, Long> = store.deadMutationCounts()

    /** 死信明细（含服务端错误码），用于展示同步失败原因。 */
    fun deadMutationDetails(): List<com.exercitare.shared.sync.DeadMutation> = store.deadMutationDetails()

    // ========== tags（离线优先：本地落库 PENDING + mutation 入队，30s 防抖上行，§9.1/§9.2）==========

    /** 标签列表（含系统预置）：直读本地库（§9.3），按 sort_order + name 排序。 */
    fun tags(): List<Tag> = store.fetchTags()

    /** 新建标签：名称 1..20 字符、无控制字符、大小写不敏感唯一、自有标签 ≤50（TagRules.kt，与服务端一致）。 */
    suspend fun createTag(name: String): Tag {
        val existing = store.fetchTags()
        val trimmed = normalizeTagName(name, existing)
        requireCanCreateTag(existing)
        val tag = store.createLocalTag(trimmed)
        scheduler.onLocalChange()
        return tag
    }

    /** 重命名标签（系统预置不可改，UI 已禁用，此处兜底）。 */
    suspend fun renameTag(tag: Tag, newName: String) {
        if (tag.isSystem) throw TagRuleException("TAG_READONLY", "系统预置标签不可修改")
        val trimmed = normalizeTagName(newName, store.fetchTags(), selfId = tag.id)
        store.renameLocalTag(tag.id, trimmed)
        scheduler.onLocalChange()
    }

    /** 删除标签（系统预置不可删，UI 已禁用，此处兜底；本地乐观摘除错题引用，服务端级联随下行收敛）。 */
    suspend fun deleteTag(tag: Tag) {
        if (tag.isSystem) throw TagRuleException("TAG_READONLY", "系统预置标签不可删除")
        store.deleteLocalTag(tag.id)
        scheduler.onLocalChange()
    }

    suspend fun createMistake(
        subjectId: Int,
        content: MistakeContent,
        difficulty: Int,
        kpIds: List<Long>,
        tagIds: List<String>,
    ): Mistake {
        requireCatalogSubject(subjectId, kpIds)
        require(content.stemText.isNotBlank()) { "题干不能为空" }
        require(content.answer.isNotBlank()) { "答案不能为空" }
        require(difficulty in 1..5) { "难度须在 1-5" }
        val normalized = content.copy(stemText = content.stemText.trim(), answer = content.answer.trim())
        val mistake = store.createLocalMistake(
            subjectId = subjectId,
            difficulty = difficulty,
            objectKey = "",
            content = normalized,
            source = "manual",
            kpIds = kpIds.distinct(),
            tagIds = tagIds.distinct(),
        )
        scheduler.onLocalChange()
        return mistake
    }

    suspend fun deleteMistake(id: String) {
        store.deleteLocalMistake(id)
        scheduler.onLocalChange()
    }

    /** 错题打标（tag_ids 全量替换，§4.1）：本地 update + op=update mutation 入队，30s 防抖上行。 */
    suspend fun setMistakeTags(mistakeId: String, tagIds: List<String>): Mistake {
        val current = store.fetchMistakes().firstOrNull { it.id == mistakeId }
            ?: throw IllegalStateException("错题不存在: $mistakeId")
        val distinct = tagIds.distinct()
        // 已超限的存量引用不阻止其它编辑，只拦截"变多"
        if (distinct.size > current.tagIds.size) requireTagCountPerMistake(distinct)
        val updated = store.updateLocalMistake(current.copy(tagIds = distinct))
        scheduler.onLocalChange()
        return updated
    }

    /** 归档/取消归档（本地 update；上行带 archived 布尔，SYNC_PROTOCOL §7.1）。 */
    suspend fun setMistakeArchived(mistakeId: String, archived: Boolean): Mistake {
        val batch = batchMistakes(listOf(mistakeId), if (archived) BatchAction.ARCHIVE else BatchAction.UNARCHIVE)
        val item = batch.results.single()
        if (item.status != BatchItemStatus.OK) throw IllegalStateException("错题不存在: $mistakeId")
        return store.fetchMistakes().first { it.id == mistakeId }
    }

    /**
     * 批量操作（离线优先：逐项本地落库 + mutation 入队，由 sync 上行；delete 为墓碑）。
     * 语义对齐 POST /mistakes/batch：ids 去重 1..100、逐项结果、部分成功、幂等（changed=false）。
     */
    suspend fun batchMistakes(ids: List<String>, action: BatchAction, tagId: String? = null): BatchResult {
        val distinct = ids.distinct()
        if (distinct.isEmpty()) throw TagRuleException("VALIDATION_FAILED", "请先选择错题")
        if (distinct.size > BATCH_MAX_IDS) throw TagRuleException("BATCH_TOO_LARGE", "一次最多处理 $BATCH_MAX_IDS 道错题")
        if ((action == BatchAction.ADD_TAG || action == BatchAction.REMOVE_TAG) && tagId.isNullOrBlank()) {
            throw TagRuleException("VALIDATION_FAILED", "请选择标签")
        }
        if (action == BatchAction.ADD_TAG && store.fetchTags().none { it.id == tagId }) {
            throw TagRuleException("TAG_NOT_FOUND", "标签不存在或已被删除")
        }
        val byId = store.fetchMistakes().associateBy { it.id }
        val nowIso = UtcTime.formatEpochSec(nowEpochSec())
        val results = distinct.map { id ->
            val m = byId[id] ?: return@map BatchItemResult(id, BatchItemStatus.NOT_FOUND)
            when (action) {
                BatchAction.ADD_TAG -> when {
                    tagId!! in m.tagIds -> BatchItemResult(id, BatchItemStatus.OK, changed = false)
                    m.tagIds.size >= TagLimits.PER_MISTAKE ->
                        BatchItemResult(id, BatchItemStatus.ERROR, code = "TAG_LIMIT_PER_MISTAKE")
                    else -> {
                        store.updateLocalMistake(m.copy(tagIds = m.tagIds + tagId))
                        BatchItemResult(id, BatchItemStatus.OK, changed = true)
                    }
                }
                BatchAction.REMOVE_TAG ->
                    if (tagId!! !in m.tagIds) BatchItemResult(id, BatchItemStatus.OK, changed = false)
                    else {
                        store.updateLocalMistake(m.copy(tagIds = m.tagIds - tagId))
                        BatchItemResult(id, BatchItemStatus.OK, changed = true)
                    }
                BatchAction.ARCHIVE ->
                    if (m.isArchived) BatchItemResult(id, BatchItemStatus.OK, changed = false)
                    else {
                        store.updateLocalMistake(m.copy(archivedAt = nowIso))
                        BatchItemResult(id, BatchItemStatus.OK, changed = true)
                    }
                BatchAction.UNARCHIVE ->
                    if (!m.isArchived) BatchItemResult(id, BatchItemStatus.OK, changed = false)
                    else {
                        store.updateLocalMistake(m.copy(archivedAt = null))
                        BatchItemResult(id, BatchItemStatus.OK, changed = true)
                    }
                BatchAction.DELETE -> {
                    store.deleteLocalMistake(id)
                    BatchItemResult(id, BatchItemStatus.OK, changed = true)
                }
            }
        }
        scheduler.onLocalChange()
        return BatchResult(results)
    }

    /**
     * 错题内容编辑（题干/答案/解析/我的答案/难度；离线优先，§9.2；对齐 iOS MistakeDetailViewModel.save）：
     * 本地 updateLocalMistake 全量回写 PENDING + op=update mutation 入队（§4.1 全量 payload，
     * tag_ids/kp_ids/subject_id 等保持原值不丢），30s 防抖上行（§9.1）。
     *
     * @param difficulty 1-5；0 = 清除（未设置）
     */
    suspend fun updateMistakeContent(mistakeId: String, content: MistakeContent, difficulty: Int): Mistake {
        require(difficulty in 0..5) { "难度须在 0-5（0=未设置）" }
        val current = store.fetchMistakes().firstOrNull { it.id == mistakeId }
            ?: throw IllegalStateException("错题不存在: $mistakeId")
        val updated = store.updateLocalMistake(current.copy(content = content, difficulty = difficulty))
        scheduler.onLocalChange()
        return updated
    }

    /** 今日复习队列：本地生成（到期 plan JOIN mistake，算法与服务端一致，默认 limit 50）。 */
    suspend fun todayQueue(limit: Int = 50): TodayQueue =
        TodayQueue(items = store.fetchDueReviewItems(UtcTime.formatEpochSec(nowEpochSec()), limit))

    /**
     * 复习评分（离线优先）：ReviewEngine 本地即时计算 + review_logs 入 PENDING 队列，
     * 30s 防抖触发上行（§9.1/§9.2），不再直连 POST /review/logs。
     */
    suspend fun grade(planId: String, mistakeId: String, grade: Grade, durationMs: Long = 0): ReviewState {
        val next = store.recordLocalReview(planId, mistakeId, grade, durationMs)
        scheduler.onLocalChange()
        return next
    }

    /**
     * 拍照录入（在线链路，ARCHITECTURE.md §5）：
     * POST /uploads/sts 申请凭证 → 对象存储预签名 PUT 直传 → 本地 mistakes 落库（PENDING）
     * + mutations 入队（user_data/mistake/create），30s 防抖触发上行（§9.1/§9.2）；
     * 服务端 OCR 回写（ocr_status NONE→RECOGNIZING→DONE）随 sync 下行覆盖本地。
     *
     * @return 本地新建的错题（PENDING，UI 即时展示用）
     */
    suspend fun captureMistake(imageBytes: ByteArray, fileExt: String, subjectId: Int, difficulty: Int): Mistake {
        requireCatalogSubject(subjectId)
        require(difficulty in 1..5) { "难度须在 1-5" }
        val sts = api.requestSts(purpose = "mistake_image", fileExt = fileExt)
        api.uploadToSts(sts.credential.url, imageBytes, imageContentType(fileExt))
        requireCatalogSubject(subjectId)
        val mistake = store.createLocalMistake(subjectId = subjectId, difficulty = difficulty, objectKey = sts.objectKey)
        scheduler.onLocalChange()
        return mistake
    }

    suspend fun captureSheetMistake(id: String, crop: ByteArray, original: ByteArray, originalExt: String, subjectId: Int): Mistake {
        requireCatalogSubject(subjectId)
        store.fetchMistakes().firstOrNull { it.id == id }?.let { return it }
        val originalSts = api.requestSts(purpose = "mistake_image", fileExt = originalExt)
        api.uploadToSts(originalSts.credential.url, original, imageContentType(originalExt))
        val cropSts = api.requestSts(purpose = "mistake_image", fileExt = "jpg")
        api.uploadToSts(cropSts.credential.url, crop, imageContentType("jpg"))
        val mistake = store.createLocalMistake(subjectId = subjectId, difficulty = 3,
            objectKey = cropSts.objectKey, id = id,
            content = MistakeContent(images = listOf(cropSts.objectKey, originalSts.objectKey)))
        scheduler.onLocalChange()
        return mistake
    }

    private fun requireCatalogSubject(subjectId: Int, kpIds: List<Long> = emptyList()) {
        require(store.fetchSubjects().any { it.id == subjectId }) {
            "学科不可用，请同步知识目录后重新选择学科"
        }
        val available = store.fetchKnowledgePoints().filter { it.subjectId == subjectId }.map { it.id }.toSet()
        require(kpIds.all { it in available }) { "知识点不可用或不属于当前学科，请重新选择" }
    }

    /**
     * 确认/修正 OCR 结果（POST /mistakes/{id}/confirm-ocr，在线动作）：
     * 成功（确认后服务端创建复习计划，§6.1）触发一轮 syncNow 拉下行回写。
     */
    suspend fun confirmOcr(mistakeId: String, content: MistakeContent, kpIds: List<Long>, accepted: Boolean): Mistake {
        val mistake = api.confirmOcr(mistakeId, content, kpIds, accepted)
        if (accepted && mistake.id != mistakeId) {
            store.applyDuplicateOcrConfirmation(mistakeId, mistake)
        }
        scheduler.syncNow()
        return mistake
    }

    // ========== practice（在线 REST 动作，协议 §7；不经本地 SSOT）==========

    /** 创建套卷（202 受理，异步生成；由 AppState 轮询推进状态）。 */
    suspend fun createPracticeSet(request: CreatePracticeSetRequest): CreatePracticeSetResponse {
        val subjects = store.fetchSubjects()
        require(subjects.isNotEmpty()) { "暂无学科目录，请先同步知识目录" }
        if (request.source == "MANUAL") {
            val mistakes = store.fetchMistakes()
            require(request.mistakeIds.orEmpty().all { id ->
                mistakes.any { mistake -> mistake.id == id && subjects.any { it.id == mistake.subjectId } }
            }) { "来源错题或学科不可用，请同步后重新选择错题" }
        }
        if (request.source == "KP") {
            val point = store.fetchKnowledgePoints().firstOrNull { it.id == request.kpId }
            require(point != null && subjects.any { it.id == point.subjectId }) {
                "知识点不可用，请同步知识目录后重新选择"
            }
        }
        return api.createPracticeSet(request)
    }

    /** 套卷历史分页（练习为在线域，不落本地库）。 */
    suspend fun practiceSets(cursor: String? = null): PracticeSetPage = api.listPracticeSets(cursor = cursor)

    /** 答题视图（首次 GET 会使 READY→IN_PROGRESS；轮询方需同时接受 READY/IN_PROGRESS）。 */
    suspend fun practiceSetDetail(id: String): PracticeSetDetail = api.getPracticeSet(id)

    /** 交卷：客观题即时判分，主观题进 LLM 判分队列。 */
    suspend fun submitPracticeAnswers(setId: String, answers: List<PracticeAnswer>): SubmitAnswersResponse =
        api.submitPracticeAnswers(setId, answers)

    /** 成绩单（is_correct=null 表示 LLM 判分中，可稍后重拉）。 */
    suspend fun practiceResult(id: String): PracticeSetResult = api.getPracticeResult(id)

    suspend fun reportPracticeProblem(problemId: String, reason: String, categories: List<String>) =
        api.reportPracticeProblem(problemId, reason, categories)

    /** 答错变式题转错题（201；新错题经 sync 下行到本地，§5.2）。 */
    suspend fun practiceItemToMistake(itemId: String): Mistake {
        val mistake = api.practiceItemToMistake(itemId)
        scheduler.syncNow()
        return mistake
    }

    // ========== catalog 读路径（直读本地库，catalog 仅下行，断网可用，§5.3/§9.3）==========

    /** 学科列表（录入/导出的学科筛选用）。 */
    fun subjects(): List<Subject> = store.fetchSubjects()

    /** 学科 → 知识点树（树组装为纯函数，见 knowledge/KnowledgeTree.kt）。 */
    fun knowledgeForest(): List<SubjectTree> =
        buildForest(store.fetchSubjects(), store.fetchKnowledgePoints(), curriculumSelection)

    /** 未按教材筛选的全量树（错题 kp 名称映射等需要覆盖所有版本的场景）。 */
    fun knowledgeForestAll(): List<SubjectTree> =
        buildForest(store.fetchSubjects(), store.fetchKnowledgePoints())

    // ========== 多教材版本（在线选择；本地 catalog 作离线回退）==========

    /** 当前教材选择（subject_id → curriculum_id）；空 = 不筛选。登录后在线加载，离线时沿用最近一次。 */
    @Volatile
    private var curriculumSelection: Map<Int, Int> = emptyMap()

    /** 教材版本列表 + 我的选择：优先在线；失败回退本地 catalog 并沿用已缓存的选择。 */
    suspend fun curricula(): CurriculaResponse {
        val online = runCatching { api.curricula() }
        online.getOrNull()?.let {
            curriculumSelection = it.selections.filter { s -> s.curriculumId > 0 }.associate { s -> s.subjectId to s.curriculumId }
            return it
        }
        val local = store.fetchCurricula()
        if (local.isEmpty()) throw online.exceptionOrNull() ?: IllegalStateException("教材版本不可用")
        return CurriculaResponse(
            curricula = local,
            selections = curriculumSelection.map { (s, c) -> CurriculumSelection(s, c) },
        )
    }

    /** 设置/清除（curriculumId=0）某学科教材版本，成功后更新筛选缓存。 */
    suspend fun selectCurriculum(subjectId: Int, curriculumId: Int): List<CurriculumSelection> {
        val selections = api.setCurriculumSelection(subjectId, curriculumId)
        curriculumSelection = selections.filter { it.curriculumId > 0 }.associate { it.subjectId to it.curriculumId }
        return selections
    }

    suspend fun knowledgeMappings(id: Long): KpMappingsResponse = api.knowledgeMappings(id)

    // ========== 班级 / 教师端（在线 REST；不落本地库、不进 sync）==========

    suspend fun orgs(): List<Org> = api.myOrgs()
    suspend fun classes(): List<SchoolClass> = api.myClasses()
    suspend fun myAssignments(): List<Assignment> = api.myAssignments()
    suspend fun createOrg(name: String, orgType: String): Org = api.createOrg(name, orgType)
    suspend fun createClass(orgId: String, name: String, grade: Int?, subjectId: Int?): SchoolClass =
        api.createClass(orgId, name, grade, subjectId)
    suspend fun previewInvite(code: String): InvitePreview = api.previewInvite(code)
    suspend fun joinByInvite(code: String, consent: Boolean): JoinResult = api.joinByInvite(code, consent)
    suspend fun leaveClass(classId: String) = api.leaveClass(classId)
    suspend fun setMistakeDetailConsent(classId: String, share: Boolean): ClassMember =
        api.setMistakeDetailConsent(classId, share)
    suspend fun classMembers(classId: String): List<ClassMember> = api.classMembers(classId)
    suspend fun removeClassMember(classId: String, userId: String) = api.removeClassMember(classId, userId)
    suspend fun classInvites(classId: String): List<Invite> = api.classInvites(classId)
    suspend fun createClassInvite(classId: String, role: String, maxUses: Int?, expiresInHours: Int?): Invite =
        api.createClassInvite(classId, role, maxUses, expiresInHours)
    suspend fun orgInvites(orgId: String): List<Invite> = api.orgInvites(orgId)
    suspend fun createOrgInvite(orgId: String, maxUses: Int?, expiresInHours: Int?): Invite =
        api.createOrgInvite(orgId, maxUses, expiresInHours)
    suspend fun revokeInvite(inviteId: String): Invite = api.revokeInvite(inviteId)
    suspend fun classStats(classId: String, days: Int?): ClassStats = api.classStats(classId, days)
    suspend fun createAssignment(classId: String, request: CreateAssignmentRequest): Assignment =
        api.createAssignment(classId, request)
    suspend fun classAssignments(classId: String): List<Assignment> = api.classAssignments(classId)
    suspend fun assignment(id: String): Assignment = api.assignment(id)
    suspend fun redispatchAssignment(id: String): Assignment = api.redispatchAssignment(id)

    /** 知识点染色统计（本地降级版：kp_id → 错题数/未掌握数；服务端 GetTree 染色为权威）。 */
    fun knowledgeOverlay(): Map<Long, KnowledgeOverlayStat> = overlayStats(store.fetchMistakes())

    /** 知识点关联边（前置关系展示用）。 */
    fun knowledgeEdges(): List<KnowledgeEdge> = store.fetchKnowledgeEdges()

    // ========== knowledge detail（在线权威数据；本地树仍走上方 catalog）==========

    suspend fun knowledgePoint(id: Long): KnowledgePointDetail = api.knowledgePoint(id)

    suspend fun knowledgeLineage(id: Long): KnowledgeLineage = api.knowledgeLineage(id)

    suspend fun knowledgeDiagnosis(id: Long): KnowledgeDiagnosis = api.knowledgeDiagnosis(id)

    // ========== stats（在线 REST；不经本地 SSOT）==========

    suspend fun statsSnapshot(subjectId: Int?, range: String): StatsSnapshot = coroutineScope {
        val overview = async { api.statsOverview() }
        val weakness = async { api.statsWeakness(subjectId = subjectId ?: 0) }
        val trend = async { api.statsTrend(range = range, subjectId = subjectId ?: 0) }
        StatsSnapshot(overview = overview.await(), weakness = weakness.await(), trend = trend.await())
    }

    // ========== export（在线 REST 动作；不经本地 SSOT）==========

    /** 创建导出任务（202 受理，异步渲染；由 AppState 轮询推进状态）。 */
    suspend fun createExport(request: CreateExportRequest): CreateExportResponse = api.createExport(request)

    /** 导出历史（读第一页；导出为在线域，不落本地库）。 */
    suspend fun exports(): ExportJobPage = api.listExports()

    /** 导出任务状态与下载地址（DONE 时 download_url 为预签名 GET，免 Bearer，由平台打开）。 */
    suspend fun exportJob(id: String): ExportJob = api.getExport(id)

    /** 下载导出 PDF 字节（预签名 URL，免 Bearer）。 */
    suspend fun downloadExportPdf(url: String): ByteArray = api.downloadExportPdf(url)

    /** file_ext → Content-Type（openapi.yaml /uploads/sts 枚举：jpg|png|heic|webp）。 */
    private fun imageContentType(fileExt: String): ContentType = when (fileExt.lowercase()) {
        "png" -> ContentType.Image.PNG
        "heic", "heif" -> ContentType("image", "heic")
        "webp" -> ContentType("image", "webp")
        else -> ContentType.Image.JPEG
    }

}
