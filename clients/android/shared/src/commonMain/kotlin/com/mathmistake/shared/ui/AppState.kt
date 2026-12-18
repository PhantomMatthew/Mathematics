package com.mathmistake.shared.ui

import com.mathmistake.shared.currentEpochSec
import com.mathmistake.shared.export.ExportPdfLoader
import com.mathmistake.shared.export.PdfPreviewController
import com.mathmistake.shared.export.PdfPreviewState
import com.mathmistake.shared.knowledge.KnowledgeOverlayStat
import com.mathmistake.shared.knowledge.SubjectTree
import com.mathmistake.shared.model.Assignment
import com.mathmistake.shared.model.ClassMember
import com.mathmistake.shared.model.ClassStats
import com.mathmistake.shared.model.CreateAssignmentRequest
import com.mathmistake.shared.model.Curriculum
import com.mathmistake.shared.model.Invite
import com.mathmistake.shared.model.InvitePreview
import com.mathmistake.shared.model.KpMappingsResponse
import com.mathmistake.shared.model.Org
import com.mathmistake.shared.model.SchoolClass
import com.mathmistake.shared.model.User
import com.mathmistake.shared.model.CreateExportRequest
import com.mathmistake.shared.model.CreatePracticeSetRequest
import com.mathmistake.shared.model.ExportJob
import com.mathmistake.shared.model.ExportOptions
import com.mathmistake.shared.model.ExportStatus
import com.mathmistake.shared.model.KnowledgeDiagnosis
import com.mathmistake.shared.model.KnowledgeEdge
import com.mathmistake.shared.model.KnowledgeLineage
import com.mathmistake.shared.model.KnowledgePointDetail
import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.model.NotificationPreferences
import com.mathmistake.shared.model.NotificationPreferencesRequest
import com.mathmistake.shared.time.UtcTime
import com.mathmistake.shared.model.MistakeContent
import com.mathmistake.shared.model.PracticeAnswer
import com.mathmistake.shared.model.PracticeSet
import com.mathmistake.shared.model.PracticeSetDetail
import com.mathmistake.shared.model.PracticeSetResult
import com.mathmistake.shared.model.PracticeSetStatus
import com.mathmistake.shared.model.PracticeSource
import com.mathmistake.shared.model.StatsRange
import com.mathmistake.shared.model.StatsSnapshot
import com.mathmistake.shared.model.Subject
import com.mathmistake.shared.model.SubmitAnswersResponse
import com.mathmistake.shared.model.Tag
import com.mathmistake.shared.model.BatchAction
import com.mathmistake.shared.sync.DeadMutation
import com.mathmistake.shared.model.TodayQueue
import com.mathmistake.shared.model.TokenPair
import com.mathmistake.shared.net.AccountCoolingException
import com.mathmistake.shared.repository.AppRepository
import com.mathmistake.shared.review.Grade
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.IO
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

enum class Screen(val label: String) {
    Login("登录"),
    Home("学习首页"),
    TodayReview("今日复习"),
    Mistakes("错题本"),
    Capture("录入"),
    Tutor("AI 导师"),
    Practice("举一反三"),
    Competition("竞赛"),
    Knowledge("知识图谱"),
    Library("资料库"),
    LearningPlan("学习计划"),
    Stats("学习报告"),
    Export("PDF 导出"),
    Settings("设置"),
    ModelPrivacy("模型与隐私"),
    Community("班级与家庭"),
    Family("家庭与家长"),
    Profile("个人资料"),
    Curricula("教材版本"),
    Notifications("通知设置"),
    Classes("班级"),
    Notebook("笔记工作区"),
    SheetImport("整页裁切导入"),
    More("更多"),
}

/**
 * 双端共用的 UI 状态抽象（MVVM 的 VM 部分）：
 * androidApp / desktopApp 各自入口只负责创建本类并交给共享 Composable。
 *
 * 数据流（本地 SQLite 为 SSOT，协议 §1）：读路径经 AppRepository 直读本地库
 * （离线可用，§9.3）；评分离线优先本地落库 + PENDING 队列防抖上行（§9.1/§9.2）；
 * 仅登录/登出等在线动作直连网关。
 */
class AppState(
    private val repo: AppRepository,
    // SQLite 读写为阻塞 IO：默认调度器用 IO（Dispatchers.Default 是 CPU 池，阻塞调用会占满线程）
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO),
) {
    val installationDeviceId get() = repo.installationDeviceId
    suspend fun notebookImage(reference:String,identity:String)=repo.notebookImage(reference,identity)
    val focusForeground = MutableStateFlow(false)
    val focusSession = MutableStateFlow<FocusSession?>(null)
    val focusControls = MutableStateFlow(false)
    suspend fun restoreFocus() {
        val currentScope = notebookScope() ?: return
        if (focusSession.value?.validateScope() == true) return
        val session = FocusSession(installationDeviceId,
            send = { p, m, b -> notebookRequest(p, m, b, currentScope) },
            sameAccount = { notebookScope() == currentScope })
        if (!focusForeground.value) session.suspendLocal()
        focusSession.value = session
        runCatching { session.reload() }
    }
    fun setFocusForeground(value: Boolean) {
        if (!value) focusSession.value?.let { session ->
            session.suspendLocal()
            scope.launch(Dispatchers.Main.immediate) { runCatching { session.background() } }
        }
        focusForeground.value = value
    }
    fun closeFocusSession(session: FocusSession) {
        session.suspendLocal()
        if (focusSession.value === session) focusSession.value = null
        scope.launch(Dispatchers.Main.immediate) { session.background(); session.invalidate() }
    }
    var notebookMistakeId: String? = null
        private set
    suspend fun notebookScope(): String? = repo.notebookScope()
    suspend fun uploadLearningImage(bytes: ByteArray, extension: String, scope: String): String =
        repo.uploadLearningImage(bytes, extension, scope)
    fun openNotebook(mistakeId: String? = null) {
        notebookMistakeId = mistakeId
        navigate(Screen.Notebook)
    }
    suspend fun notebookRequest(
        path: String, method: String = "GET", body: kotlinx.serialization.json.JsonElement? = null,
        expectedScope: String? = null,
    ): kotlinx.serialization.json.JsonObject = repo.notebookRequest(path, method, body, expectedScope)
    suspend fun captureSheetMistake(id: String, crop: ByteArray, original: ByteArray, originalExt: String, subjectId: Int): Mistake =
        repo.captureSheetMistake(id, crop, original, originalExt, subjectId)
    fun resumeSheetMistake(mistake: Mistake, navigateToCapture: Boolean = true) {
        _captureMistake.value = mistake
        _ocrPreview.value = null
        if (navigateToCapture) navigate(Screen.Capture)
    }
    private val _screen = MutableStateFlow(Screen.Login)
    val screen: StateFlow<Screen> = _screen

    private val _tutorQuestion = MutableStateFlow("")
    val tutorQuestion: StateFlow<String> = _tutorQuestion

    private val _token = MutableStateFlow<TokenPair?>(null)
    val token: StateFlow<TokenPair?> = _token

    private val _today = MutableStateFlow<TodayQueue?>(null)
    val today: StateFlow<TodayQueue?> = _today

    private val _mistakes = MutableStateFlow<List<Mistake>>(emptyList())
    val mistakes: StateFlow<List<Mistake>> = _mistakes

    /**
     * 标签状态（直读本地库，离线可用，§9.3；含系统预置，isSystem 标注不可改/删）：
     * tags = 按 sort_order+name 排序的全量标签；tagFilter = 错题屏筛选 chips 单选（null = 全部）。
     */
    private val _tags = MutableStateFlow<List<Tag>>(emptyList())
    val tags: StateFlow<List<Tag>> = _tags

    private val _tagFilter = MutableStateFlow<Set<String>>(emptySet())

    /** 标签筛选（多选，AND；空 = 全部，上限 10）。 */
    val tagFilter: StateFlow<Set<String>> = _tagFilter

    private val _archiveMode = MutableStateFlow(ArchiveMode.EXCLUDE)
    val archiveMode: StateFlow<ArchiveMode> = _archiveMode

    private val _batchNotice = MutableStateFlow<String?>(null)

    /** 最近一次批量操作结果摘要（成功/失败数）。 */
    val batchNotice: StateFlow<String?> = _batchNotice

    /**
     * 录入链路状态（ARCHITECTURE.md §5）：选图后为本地新建的错题（PENDING）；
     * ocr_status 随 sync 下行推进（NONE→RECOGNIZING→DONE），DONE 后可编辑确认；
     * 确认/放弃后置 null 回到选图入口。
     */
    private val _captureMistake = MutableStateFlow<Mistake?>(null)
    val captureMistake: StateFlow<Mistake?> = _captureMistake

    /**
     * 端侧 OCR 预览文本（仅 Android 由 ML Kit 注入，Desktop 恒为 null）。
     * 只进 UI 状态：不写本地库、不进同步 payload，权威结果（含公式 LaTeX）以服务端 OCR 为准；
     * 录入屏仅在 ocr_status 非 DONE 时展示。
     */
    private val _ocrPreview = MutableStateFlow<String?>(null)
    val ocrPreview: StateFlow<String?> = _ocrPreview

    /**
     * busy 为计数器派生（并发 run 互不覆盖：任一操作进行中即 true，全部结束才 false），
     * 替代布尔置位——并发两个 run 时先结束者不再误清 busy。
     */
    private val _busyCount = MutableStateFlow(0)
    val busy: StateFlow<Boolean> = _busyCount.map { it > 0 }
        .stateIn(scope, SharingStarted.Eagerly, false)

    private val _error = MutableStateFlow<String?>(null)
    val error: StateFlow<String?> = _error

    /**
     * 死信可见性（§9.2，最小版）：各 scope 的 DEAD mutation 计数（scope → 条数），
     * 随错题/队列刷新更新；非空表示有同步失败待人工关注。行级标记 UI 后续再做。
     */
    private val _deadMutations = MutableStateFlow<Map<String, Long>>(emptyMap())
    val deadMutations: StateFlow<Map<String, Long>> = _deadMutations

    /** 平台层降级/失败提示（如图片读取失败、超限压缩失败），走统一 error 通道。 */
    fun showPlatformError(message: String) {
        _error.value = message
    }

    /**
     * 注销冷静期恢复待确认状态：已注销号码在冷静期（15 天）内登录返回 409 ACCOUNT_COOLING
     * 时暂存的服务端 message 原文 + 重试参数（手机号/验证码）；非 null 时登录页弹确认框，
     * 确认后带 confirm_restore=true 用同一验证码重试（409 未消费验证码），取消仅清本状态。
     */
    data class CoolingRestorePrompt(val phone: String, val code: String, val message: String)

    private val _coolingRestore = MutableStateFlow<CoolingRestorePrompt?>(null)
    val coolingRestore: StateFlow<CoolingRestorePrompt?> = _coolingRestore

    /**
     * 练习链路状态（在线 REST，协议 §7；不经本地 SSOT）：
     * 列表 → 创建（异步生成，轮询）→ 答题 → 交卷 → 成绩单。
     * detail 非 null 时 UI 展示套卷详情/答题/成绩子屏，null 时展示列表子屏。
     */
    private val _practiceSets = MutableStateFlow<List<PracticeSet>>(emptyList())
    val practiceSets: StateFlow<List<PracticeSet>> = _practiceSets

    private val _practiceNextCursor = MutableStateFlow<String?>(null)
    val practiceNextCursor: StateFlow<String?> = _practiceNextCursor

    private val _practiceDetail = MutableStateFlow<PracticeSetDetail?>(null)
    val practiceDetail: StateFlow<PracticeSetDetail?> = _practiceDetail

    /** 交卷响应（preliminary_score / pending_llm），交卷成功到加载成绩单之间展示。 */
    private val _practiceSubmission = MutableStateFlow<SubmitAnswersResponse?>(null)
    val practiceSubmission: StateFlow<SubmitAnswersResponse?> = _practiceSubmission

    private val _practiceResult = MutableStateFlow<PracticeSetResult?>(null)
    val practiceResult: StateFlow<PracticeSetResult?> = _practiceResult

    /**
     * 知识图谱状态（全走本地库：catalog 仅下行 + mistakes 染色，断网可用，§5.3/§9.3）：
     * forest = 学科 → 知识点树；overlay = kp_id → 错题数/未掌握数（本地降级染色）；
     * edges = 前置关系（knowledge_edges，无数据时为空）。
     */
    private val _knowledgeForest = MutableStateFlow<List<SubjectTree>>(emptyList())
    val knowledgeForest: StateFlow<List<SubjectTree>> = _knowledgeForest

    private val _knowledgeOverlay = MutableStateFlow<Map<Long, KnowledgeOverlayStat>>(emptyMap())
    val knowledgeOverlay: StateFlow<Map<Long, KnowledgeOverlayStat>> = _knowledgeOverlay

    private val _knowledgeEdges = MutableStateFlow<List<KnowledgeEdge>>(emptyList())
    val knowledgeEdges: StateFlow<List<KnowledgeEdge>> = _knowledgeEdges

    /** kp_id → 名称（未按教材筛选，覆盖全部版本；错题详情等引用任意版本知识点时使用）。 */
    private val _kpNames = MutableStateFlow<Map<Long, String>>(emptyMap())
    val kpNames: StateFlow<Map<Long, String>> = _kpNames

    private val _knowledgeMappings = MutableStateFlow<KpMappingsResponse?>(null)
    val knowledgeMappings: StateFlow<KpMappingsResponse?> = _knowledgeMappings

    /** 教材版本列表与我的选择（subject_id → curriculum_id；无选择 = 不筛选，永不默认某个版本）。 */
    private val _curricula = MutableStateFlow<List<Curriculum>>(emptyList())
    val curricula: StateFlow<List<Curriculum>> = _curricula

    private val _curriculumSelections = MutableStateFlow<Map<Int, Int>>(emptyMap())
    val curriculumSelections: StateFlow<Map<Int, Int>> = _curriculumSelections

    private val _knowledgePoint = MutableStateFlow<KnowledgePointDetail?>(null)
    val knowledgePoint: StateFlow<KnowledgePointDetail?> = _knowledgePoint

    private val _knowledgeLineage = MutableStateFlow<KnowledgeLineage?>(null)
    val knowledgeLineage: StateFlow<KnowledgeLineage?> = _knowledgeLineage

    private val _knowledgeDiagnosis = MutableStateFlow<KnowledgeDiagnosis?>(null)
    val knowledgeDiagnosis: StateFlow<KnowledgeDiagnosis?> = _knowledgeDiagnosis

    private var knowledgePointJob: Job? = null
    private var knowledgeLineageJob: Job? = null
    private var knowledgeDiagnosisJob: Job? = null
    private var knowledgeMappingsJob: Job? = null

    /** 学科列表（本地 catalog subjects 表；录入/导出筛选用，未同步时为空）。 */
    private val _subjects = MutableStateFlow<List<Subject>>(emptyList())
    val subjects: StateFlow<List<Subject>> = _subjects

    /** 录入屏学科/难度选择（默认沿用历史占位值：学科 1、难度 3）。 */
    private val _captureSubjectId = MutableStateFlow<Int?>(null)
    val captureSubjectId: StateFlow<Int?> = _captureSubjectId

    private val _captureDifficulty = MutableStateFlow(3)
    val captureDifficulty: StateFlow<Int> = _captureDifficulty

    /**
     * 导出链路状态（在线 REST，openapi.yaml export 域；不经本地 SSOT）：
     * 创建（202 异步渲染）→ 历史列表（PENDING/RENDERING 轮询至 DONE/FAILED）→ 平台打开。
     */
    private val _exports = MutableStateFlow<List<ExportJob>>(emptyList())
    val exports: StateFlow<List<ExportJob>> = _exports

    /** 导出 PDF 应用内预览状态机（下载 + 过期刷新，见 export/PdfPreview.kt）。 */
    private val pdfPreviewController = PdfPreviewController(
        scope,
        ExportPdfLoader(fetchJob = repo::exportJob, download = repo::downloadExportPdf, nowEpochSec = ::currentEpochSec),
    )
    val pdfPreview: StateFlow<PdfPreviewState> = pdfPreviewController.state

    fun openExportPreview(job: ExportJob) = pdfPreviewController.open(job)

    fun closeExportPreview() = pdfPreviewController.close()

    private val _stats = MutableStateFlow<StatsSnapshot?>(null)
    val stats: StateFlow<StatsSnapshot?> = _stats

    private var statsJob: Job? = null

    init {
        // 启动登录态：access token 仍有效则直接进首页并触发一轮同步
        // （对齐 iOS AppEnvironment.live；本地数据离线可读，恢复后立即刷新队列）
        scope.launch {
            val tokens = repo.restoreSession() ?: return@launch
            _token.value = tokens
            _screen.value = Screen.Home
            refreshToday()
            refreshMistakes()
            refreshTags()
            consumePendingPush()
        }
    }

    fun navigate(to: Screen) {
        _screen.value = to
    }

    fun refreshHome() {
        refreshProfile()
        refreshToday()
        refreshMistakes()
        refreshStats()
        refreshKnowledge()
    }

    fun openTutor(question: String = "") {
        _tutorQuestion.value = question.trim()
        navigate(Screen.Tutor)
    }

    private var pendingPushRoute: PushRoute? = null

    /** 推送/深链入口：未登录先暂存，登录（或会话恢复）后再跳；目标不可达时降级到班级或首页。 */
    fun handlePushRoute(route: PushRoute) {
        if (_token.value == null) {
            pendingPushRoute = route
            return
        }
        pendingPushRoute = null
        scope.launch { applyPushRoute(route) }
    }

    private fun consumePendingPush() {
        pendingPushRoute?.let { handlePushRoute(it) }
    }

    private suspend fun applyPushRoute(route: PushRoute) {
        when (route) {
            PushRoute.Home -> navigate(Screen.Home)
            is PushRoute.ClassHome -> openClasses()
            is PushRoute.PracticeSet -> {
                val mine = runCatching { repo.myAssignments() }.getOrNull()
                val withdrawn = mine?.any { it.withdrawn && myRow(it)?.practiceSetId == route.setId } == true
                if (withdrawn) {
                    openClasses()
                    return
                }
                navigate(Screen.Practice)
                openPracticeSet(route.setId).join()
                if (_error.value != null) openClasses()
            }
            is PushRoute.ClassAssignment -> {
                navigate(Screen.Classes)
                runCatching {
                    _classes.value = repo.classes()
                    _orgs.value = runCatching { repo.orgs() }.getOrDefault(_orgs.value)
                }
                val c = _classes.value.firstOrNull { it.id == route.classId && it.myRole == com.mathmistake.shared.model.OrgRole.TEACHER }
                    ?: _classes.value.firstOrNull { it.id == route.classId && it.myRole == com.mathmistake.shared.model.OrgRole.ORG_ADMIN }
                if (c == null) {
                    openClasses()
                    return
                }
                openManagedClass(c).join()
                openAssignment(route.assignmentId).join()
            }
        }
    }

    /**
     * 在线登录；命中注销冷静期（409 ACCOUNT_COOLING）时不记 error，转为 coolingRestore
     * 待确认状态交给登录页弹窗（验证码输入保留）。
     */
    fun login(phone: String, code: String, confirmRestore: Boolean = false) = run("登录失败") {
        try {
            _token.value = repo.login(phone, code, confirmRestore)
            _coolingRestore.value = null
            navigate(Screen.Home)
            refreshToday()
            refreshMistakes()
            refreshTags()
            consumePendingPush()
        } catch (e: AccountCoolingException) {
            _coolingRestore.value = CoolingRestorePrompt(phone, code, e.message ?: "")
        }
    }
    suspend fun previewLearnerHandoff(code: String) = repo.previewLearnerHandoff(code)
    fun learnerLogin(credentials: kotlinx.serialization.json.JsonObject) = run("独立学习账号登录失败") {
        _token.value = repo.learnerLogin(credentials)
        _coolingRestore.value = null
        navigate(Screen.Home)
        refreshToday(); refreshMistakes(); refreshTags(); consumePendingPush()
    }

    /** 确认恢复已注销账号：用同一手机号+验证码带 confirm_restore=true 重试登录。 */
    fun confirmRestoreLogin() {
        val prompt = _coolingRestore.value ?: return
        login(prompt.phone, prompt.code, confirmRestore = true)
    }

    /** 放弃恢复：仅清待确认状态，留在登录页（验证码输入保留，可换号或重新获取）。 */
    fun dismissRestorePrompt() {
        _coolingRestore.value = null
    }

    /** 本地生成到期队列（§9.3 离线可用），不打 GET /review/today。 */
    fun refreshToday() = run("加载今日复习失败") {
        _today.value = repo.todayQueue()
        _deadMutations.value = repo.deadMutationCounts()
    }

    /** 直读本地错题表（§9.3 离线可用），不打 GET /mistakes。 */
    fun refreshMistakes() = run("加载错题失败") {
        _mistakes.value = repo.mistakes()
        _deadMutations.value = repo.deadMutationCounts()
    }

    /** 直读本地标签表（§9.3 离线可用，含系统预置）；筛选指向已删标签时自动剔除。 */
    fun refreshTags() = run("加载标签失败") {
        _tags.value = repo.tags()
        val ids = _tags.value.map { it.id }.toSet()
        if (!ids.containsAll(_tagFilter.value)) _tagFilter.value = _tagFilter.value.intersect(ids)
    }

    /** 切换某标签的筛选状态（多选 AND，≤10）；null = 清空。 */
    fun selectTagFilter(tagId: String?) {
        _tagFilter.value = when {
            tagId == null -> emptySet()
            tagId in _tagFilter.value -> _tagFilter.value - tagId
            _tagFilter.value.size >= TagLimits.PER_MISTAKE -> _tagFilter.value
            else -> _tagFilter.value + tagId
        }
    }

    fun setArchiveMode(mode: ArchiveMode) {
        _archiveMode.value = mode
    }

    fun clearBatchNotice() {
        _batchNotice.value = null
    }

    private val _deadDetails = MutableStateFlow<List<DeadMutation>>(emptyList())

    /** 死信明细（含错误码），横幅展示具体原因。 */
    val deadDetails: StateFlow<List<DeadMutation>> = _deadDetails

    /** 批量操作（本地 + sync；delete 为墓碑）：返回摘要写入 batchNotice。 */
    fun batchMistakes(ids: Collection<String>, action: BatchAction, tagId: String? = null, onDone: () -> Unit = {}) =
        run("批量操作失败") {
            val result = repo.batchMistakes(ids.toList(), action, tagId)
            val firstCode = result.results.firstOrNull { it.code.isNotEmpty() }?.code
            _batchNotice.value = batchSummary(result.succeeded, result.failed, firstCode)
            refreshMistakes()
            onDone()
        }

    fun setMistakeArchived(id: String, archived: Boolean) = run("归档失败") {
        repo.setMistakeArchived(id, archived)
        refreshMistakes()
    }

    /** 新建标签（离线优先：本地 PENDING + mutation 入队，30s 防抖上行，§9.1/§9.2）。 */
    fun createTag(name: String) = run("新建标签失败") {
        repo.createTag(name)
        refreshTags()
    }

    /** 重命名标签（系统预置不可改；本地 update + mutation 入队上行）。 */
    fun renameTag(tag: Tag, newName: String) = run("重命名标签失败") {
        repo.renameTag(tag, newName)
        refreshTags()
    }

    /** 删除标签（系统预置不可删；本地整行移除 + delete mutation 入队上行）。 */
    fun deleteTag(tag: Tag) = run("删除标签失败") {
        repo.deleteTag(tag)
        refreshTags()
    }

    fun createMistake(subjectId: Int, content: MistakeContent, difficulty: Int, kpIds: List<Long>, tagIds: List<String>) =
        run("新建错题失败") {
            repo.createMistake(subjectId, content, difficulty, kpIds, tagIds)
            refreshMistakes()
        }

    fun deleteMistake(id: String) = run("删除错题失败") {
        repo.deleteMistake(id)
        refreshMistakes()
    }

    /** 保存错题打标（tag_ids 全量替换，§4.1）：本地 update + mutation 入队上行，列表即时刷新。 */
    fun saveMistakeTags(mistakeId: String, tagIds: List<String>) = run("保存标签失败") {
        repo.setMistakeTags(mistakeId, tagIds)
        refreshMistakes()
    }

    /**
     * 保存错题内容编辑（题干/答案/解析/我的答案/难度，difficulty 0 = 清除）：
     * 本地全量回写 PENDING + update mutation 入队上行（tag_ids/kp_ids 保持原值，§4.1），
     * 本地库 SSOT，列表/详情即时反映。
     */
    fun updateMistakeContent(mistakeId: String, content: MistakeContent, difficulty: Int) = run("保存错题失败") {
        repo.updateMistakeContent(mistakeId, content, difficulty)
        refreshMistakes()
    }

    /** 离线优先：本地即时计算回写 + review_logs 入 PENDING 队列，30s 防抖上行（§9.1/§9.2）。 */
    fun grade(planId: String, mistakeId: String, grade: Grade, durationMs: Long = 0) =
        run("提交复习结果失败") {
            repo.grade(planId, mistakeId, grade, durationMs)
            _today.value = repo.todayQueue() // 本地读，即时反映新队列
        }

    /**
     * 平台选图回调（字节已就绪）：STS 直传 → 本地落库 PENDING → 30s 防抖上行（§9.1/§9.2）。
     * subjectId/difficulty 缺省时取录入屏选择器当前值；学科必须仍在目录中。
     */
    fun onCaptureImage(bytes: ByteArray, fileExt: String, subjectId: Int? = null, difficulty: Int? = null) =
        run("录入失败") {
            _ocrPreview.value = null // 新一轮录入，清空上次端侧预览（ML Kit 回调随后重新注入）
            _captureMistake.value = repo.captureMistake(
                bytes,
                fileExt,
                subjectId ?: _captureSubjectId.value ?: error("请先同步知识目录并选择学科"),
                difficulty ?: _captureDifficulty.value,
            )
            refreshMistakes()
        }

    /** 平台注入端侧 OCR 预览（Android ML Kit 回调；识别失败传 null 即不展示）。 */
    fun setOcrPreview(text: String?) {
        _ocrPreview.value = text
    }

    /** 录入屏学科选择（本地 catalog subjects；未同步时 UI 显示提示）。 */
    fun selectCaptureSubject(subjectId: Int?) {
        _captureSubjectId.value = subjectId
    }

    /** 录入屏难度选择（1-5）。 */
    fun selectCaptureDifficulty(difficulty: Int) {
        _captureDifficulty.value = difficulty.coerceIn(1, 5)
    }

    /**
     * 手动刷新识别状态：触发一轮同步（服务端 OCR 回写随下行覆盖，§5.2），再直读本地库。
     * 同步异步执行，本次读到的可能仍是旧状态，稍后可再次刷新。
     */
    fun refreshCapture() = run("刷新识别状态失败") {
        repo.syncNow()
        val id = _captureMistake.value?.id ?: return@run
        _captureMistake.value = repo.mistakes().firstOrNull { it.id == id } ?: _captureMistake.value
    }

    /**
     * 确认/放弃 OCR 结果（在线动作 POST /mistakes/{id}/confirm-ocr）：
     * 确认后服务端创建复习计划（§6.1），随 sync 下行进今日队列。
     */
    fun confirmCapture(stemText: String, accepted: Boolean) = run("确认失败") {
        val current = _captureMistake.value ?: return@run
        repo.confirmOcr(
            mistakeId = current.id,
            content = current.content.copy(stemText = stemText),
            kpIds = current.kpIds,
            accepted = accepted,
        )
        _captureMistake.value = null
        _ocrPreview.value = null // 确认/放弃后隐藏端侧预览
        refreshMistakes()
    }

    /**
     * 登出：repo 尽力清场（token + 全部 scope 本地库 + 冲突快照 + catalog ETag，
     * 单项失败不中断），随后清内存 UI 态（防新账号看到旧账号列表残留），最后跳登录页。
     */
    fun logout() = run("登出失败") {
        focusSession.value?.invalidate(); focusSession.value = null; focusControls.value = false
        repo.logout()
        resetSessionState()
        navigate(Screen.Login)
    }

    fun deleteAccount() = run("注销失败，请重试") {
        focusSession.value?.invalidate(); focusSession.value = null; focusControls.value = false
        repo.deleteAccount()
        resetSessionState()
        navigate(Screen.Login)
    }

    /** 登出后清空全部用户数据态并停止轮询（录入学科/难度回默认值）。 */
    private fun resetSessionState() {
        practiceSetsPollJob?.cancel()
        practiceDetailPollJob?.cancel()
        practiceLoadMoreJob?.cancel()
        exportsPollJob?.cancel()
        pdfPreviewController.close()
        statsJob?.cancel()
        knowledgePointJob?.cancel()
        knowledgeLineageJob?.cancel()
        knowledgeDiagnosisJob?.cancel()
        knowledgeMappingsJob?.cancel()
        _token.value = null
        _today.value = null
        _mistakes.value = emptyList()
        _tags.value = emptyList()
        _tagFilter.value = emptySet()
        _archiveMode.value = ArchiveMode.EXCLUDE
        _batchNotice.value = null
        _deadDetails.value = emptyList()
        _notificationPrefs.value = null
        _notificationNotice.value = null
        _assignmentNotice.value = null
        _captureMistake.value = null
        _ocrPreview.value = null
        _coolingRestore.value = null
        _practiceSets.value = emptyList()
        _practiceNextCursor.value = null
        _practiceDetail.value = null
        _practiceSubmission.value = null
        _practiceResult.value = null
        _knowledgeForest.value = emptyList()
        _knowledgeOverlay.value = emptyMap()
        _knowledgeEdges.value = emptyList()
        _kpNames.value = emptyMap()
        _knowledgeMappings.value = null
        _curricula.value = emptyList()
        _curriculumSelections.value = emptyMap()
        resetClassState()
        _knowledgePoint.value = null
        _knowledgeLineage.value = null
        _knowledgeDiagnosis.value = null
        _subjects.value = emptyList()
        _captureSubjectId.value = null
        _captureDifficulty.value = 3
        _exports.value = emptyList()
        _profile.value = null
        _stats.value = null
        _deadMutations.value = emptyMap()
    }

    // ========== practice（在线 REST，协议 §7）==========

    /** 刷新第一页；存在 GENERATING 套卷时启动列表轮询（每 2.5s，直到没有生成中的套卷）。 */
    fun refreshPracticeSets() = run("加载练习列表失败") {
        applyPracticeFirstPage(repo.practiceSets(), resetHistory = true)
    }

    private var practiceLoadMoreJob: Job? = null

    fun loadMorePracticeSets() {
        if (practiceLoadMoreJob?.isActive == true) return
        val cursor = _practiceNextCursor.value ?: return
        practiceLoadMoreJob = run("加载更多练习失败") {
            val page = repo.practiceSets(cursor)
            _practiceSets.value = appendPracticePage(_practiceSets.value, page)
            _practiceNextCursor.value = nextPracticeCursor(page)
        }
    }

    /**
     * 创建套卷（MANUAL 手选错题 / KP 按知识点 / SMART 智能组卷；202 异步生成）：
     * 成功后刷新列表并启动轮询，GENERATING 套卷由列表轮询推进状态。
     */
    fun createPracticeSet(source: String, mistakeIds: List<String>, kpId: Long?, perMistake: Int, timeLimitS: Int?) =
        run("创建套卷失败") {
            repo.createPracticeSet(
                CreatePracticeSetRequest(
                    source = source,
                    mistakeIds = if (source == PracticeSource.MANUAL) mistakeIds else null,
                    kpId = if (source == PracticeSource.KP) kpId else null,
                    perMistake = perMistake,
                    timeLimitS = timeLimitS,
                ),
            )
            applyPracticeFirstPage(repo.practiceSets())
        }

    private fun applyPracticeFirstPage(page: com.mathmistake.shared.model.PracticeSetPage, resetHistory: Boolean = false) {
        _practiceSets.value = if (resetHistory) page.items else mergePracticeFirstPage(_practiceSets.value, page)
        _practiceNextCursor.value = nextPracticeCursor(page)
        if (page.items.any { it.status == PracticeSetStatus.GENERATING }) startPracticeSetsPolling()
    }

    /**
     * 打开套卷：GENERATING 启动详情轮询（首次 GET 会使 READY→IN_PROGRESS，
     * 两者都视为可答题并停止轮询）；FINISHED 直接加载成绩单。
     */
    fun openPracticeSet(id: String) = run("加载套卷失败") {
        practiceDetailPollJob?.cancel()
        val detail = repo.practiceSetDetail(id)
        _practiceDetail.value = detail
        _practiceSubmission.value = null
        _practiceResult.value = null
        when (detail.set.status) {
            PracticeSetStatus.GENERATING -> startPracticeDetailPolling(id)
            PracticeSetStatus.FINISHED -> loadPracticeResult(id)
        }
    }

    /** 交卷：成功后展示 preliminary_score / pending_llm，并刷新列表（状态推进 FINISHED）。 */
    fun submitPractice(setId: String, answers: List<PracticeAnswer>) = run("交卷失败") {
        practiceDetailPollJob?.cancel()
        _practiceSubmission.value = repo.submitPracticeAnswers(setId, answers)
        applyPracticeFirstPage(repo.practiceSets())
    }

    /** 加载/手动刷新成绩单（is_correct=null 的主观题 LLM 判分中，可稍后重拉）。 */
    fun loadPracticeResult(setId: String) = run("加载成绩单失败") {
        _practiceResult.value = repo.practiceResult(setId)
    }

    fun reportPracticeProblem(
        problemId: String,
        reason: String,
        categories: List<String>,
        onSuccess: () -> Unit = {},
    ) = run("提交题目举报失败") {
        repo.reportPracticeProblem(problemId, reason, categories)
        onSuccess()
    }

    /** 答错变式题一键转错题（201；新错题经 sync 下行到本地，异步刷新本地错题列表）。 */
    fun practiceItemToMistake(itemId: String) = run("加入错题本失败") {
        repo.practiceItemToMistake(itemId)
        refreshMistakes()
    }

    /** 退出套卷详情回到列表（取消详情轮询，清空答题/成绩状态）。 */
    fun closePracticeSet() {
        practiceDetailPollJob?.cancel()
        _practiceDetail.value = null
        _practiceSubmission.value = null
        _practiceResult.value = null
    }

    private var practiceSetsPollJob: Job? = null
    private var practiceDetailPollJob: Job? = null

    /** 列表轮询（GENERATING 套卷状态推进）；轮询不打 busy，失败仅记 error。最多 POLL_MAX_ATTEMPTS 次，超时提示手动刷新。 */
    private fun startPracticeSetsPolling() {
        if (practiceSetsPollJob?.isActive == true) return
        practiceSetsPollJob = scope.launch {
            var attempts = 0
            while (isActive) {
                if (attempts >= POLL_MAX_ATTEMPTS) {
                    _error.value = "套卷生成等待超时，请稍后手动刷新"
                    break
                }
                attempts++
                delay(PRACTICE_POLL_INTERVAL_MS)
                val page = runCatching { repo.practiceSets() }
                    .onFailure {
                        if (it is CancellationException) throw it
                        _error.value = "刷新练习列表失败: ${it.message}"
                    }
                    .getOrNull() ?: break
                applyPracticeFirstPage(page)
                if (page.items.none { it.status == PracticeSetStatus.GENERATING }) break
            }
        }
    }

    /**
     * 详情轮询：GENERATING→可答题即停。READY 和 IN_PROGRESS 都视为可答题
     * （已知服务端行为：首次 GET 会使 READY→IN_PROGRESS）。最多 POLL_MAX_ATTEMPTS 次，超时提示手动刷新。
     */
    private fun startPracticeDetailPolling(id: String) {
        practiceDetailPollJob?.cancel()
        practiceDetailPollJob = scope.launch {
            var attempts = 0
            while (isActive) {
                if (attempts >= POLL_MAX_ATTEMPTS) {
                    _error.value = "套卷生成等待超时，请稍后重新打开"
                    break
                }
                attempts++
                delay(PRACTICE_POLL_INTERVAL_MS)
                val detail = runCatching { repo.practiceSetDetail(id) }
                    .onFailure {
                        if (it is CancellationException) throw it
                        _error.value = "刷新套卷状态失败: ${it.message}"
                    }
                    .getOrNull() ?: break
                _practiceDetail.value = detail
                if (detail.set.status != PracticeSetStatus.GENERATING) break
            }
            if (_practiceDetail.value?.set?.status == PracticeSetStatus.FINISHED) {
                loadPracticeResult(id)
            }
        }
    }

    // ========== knowledge（本地库直读，断网可用，§9.3）==========

    /** 刷新学科列表（录入/导出筛选用；本地 catalog subjects 表）。 */
    fun refreshSubjects() = run("加载学科失败") {
        _subjects.value = repo.subjects()
        if (_subjects.value.none { it.id == _captureSubjectId.value }) {
            _captureSubjectId.value = null
        }
    }

    /** 刷新知识图谱：学科树 + 错题染色 + 前置边（全部本地读，离线可用）。 */
    fun refreshKnowledge() = run("加载知识图谱失败") {
        _knowledgeForest.value = repo.knowledgeForest()
        _kpNames.value = kpNameMap(repo.knowledgeForestAll())
        _knowledgeOverlay.value = repo.knowledgeOverlay()
        _knowledgeEdges.value = repo.knowledgeEdges()
    }

    /** 仅刷新知识点树（错题详情 kp 名称映射 / 导出知识点筛选用；本地 catalog，离线可用）。 */
    fun refreshKnowledgeForest() = run("加载知识点失败") {
        _knowledgeForest.value = repo.knowledgeForest()
        _kpNames.value = kpNameMap(repo.knowledgeForestAll())
    }

    // ========== 教材版本（设置 → 教材版本；选择在线保存，树/选择器按选择筛选，无选择回退全部）==========

    fun openCurricula() {
        navigate(Screen.Curricula)
        refreshCurricula()
    }

    fun refreshCurricula() = run("加载教材版本失败") {
        val resp = repo.curricula()
        _curricula.value = resp.curricula
        _curriculumSelections.value = resp.selections.filter { it.curriculumId > 0 }.associate { it.subjectId to it.curriculumId }
        refreshSubjects()
        _knowledgeForest.value = repo.knowledgeForest()
    }

    /** curriculumId=0 清除该学科的选择（回到不筛选）。 */
    fun selectCurriculum(subjectId: Int, curriculumId: Int) = run("设置教材版本失败") {
        try {
            val selections = repo.selectCurriculum(subjectId, curriculumId)
            _curriculumSelections.value = selections.filter { it.curriculumId > 0 }.associate { it.subjectId to it.curriculumId }
            _knowledgeForest.value = repo.knowledgeForest()
        } catch (e: com.mathmistake.shared.net.ApiHttpException) {
            val msg = curriculumErrorMessage(e) ?: throw e
            _error.value = "设置教材版本失败: $msg"
        }
    }

    // ========== knowledge detail（在线权威；切换知识点时取消旧请求）==========

    fun refreshKnowledgePoint(id: Long) {
        knowledgePointJob?.cancel()
        _knowledgePoint.value = null
        knowledgePointJob = run("加载知识点详情失败") {
            _knowledgePoint.value = repo.knowledgePoint(id)
        }
    }

    /** 其他教材版本中的等价/部分对应知识点（失败静默为空，不影响详情主体）。 */
    fun refreshKnowledgeMappings(id: Long) {
        knowledgeMappingsJob?.cancel()
        _knowledgeMappings.value = null
        knowledgeMappingsJob = scope.launch {
            _knowledgeMappings.value = runCatching { repo.knowledgeMappings(id) }
                .onFailure { if (it is CancellationException) throw it }
                .getOrNull()
            if (_curricula.value.isEmpty()) {
                runCatching { repo.curricula() }.getOrNull()?.let { _curricula.value = it.curricula }
            }
        }
    }

    fun refreshKnowledgeLineage(id: Long) {
        knowledgeLineageJob?.cancel()
        _knowledgeLineage.value = null
        knowledgeLineageJob = run("加载知识脉络失败") {
            _knowledgeLineage.value = repo.knowledgeLineage(id)
        }
    }

    fun refreshKnowledgeDiagnosis(id: Long) {
        knowledgeDiagnosisJob?.cancel()
        _knowledgeDiagnosis.value = null
        knowledgeDiagnosisJob = run("加载薄弱诊断失败") {
            _knowledgeDiagnosis.value = repo.knowledgeDiagnosis(id)
        }
    }

    fun closeKnowledgeDetail() {
        knowledgePointJob?.cancel()
        knowledgeLineageJob?.cancel()
        knowledgeDiagnosisJob?.cancel()
        knowledgeMappingsJob?.cancel()
        _knowledgeMappings.value = null
        _knowledgePoint.value = null
        _knowledgeLineage.value = null
        _knowledgeDiagnosis.value = null
    }

    // ========== stats（在线 REST；筛选变化取消旧请求，避免旧快照覆盖新筛选）==========

    fun refreshStats(subjectId: Int? = null, range: String = StatsRange.WEEK) {
        statsJob?.cancel()
        statsJob = run("加载统计失败") {
            _stats.value = repo.statsSnapshot(subjectId, range)
        }
    }

    // ========== 班级 / 教师端（在线 REST，org-svc；不落本地库、不进 sync SSOT）==========

    private val _orgs = MutableStateFlow<List<Org>>(emptyList())
    val orgs: StateFlow<List<Org>> = _orgs

    private val _classes = MutableStateFlow<List<SchoolClass>>(emptyList())
    val classes: StateFlow<List<SchoolClass>> = _classes

    private val _myAssignments = MutableStateFlow<List<Assignment>>(emptyList())
    val myAssignments: StateFlow<List<Assignment>> = _myAssignments

    private val _invitePreview = MutableStateFlow<InvitePreview?>(null)
    val invitePreview: StateFlow<InvitePreview?> = _invitePreview

    /** 班级屏成功类提示（加入/退出/创建等），与 error 分开展示。 */
    private val _notice = MutableStateFlow<String?>(null)
    val notice: StateFlow<String?> = _notice

    /** 学生对各班「向老师开放错题明细」的最近一次设置（服务端不提供读取接口，仅本会话已知值；缺省关闭）。 */
    private val _detailConsent = MutableStateFlow<Map<String, Boolean>>(emptyMap())
    val detailConsent: StateFlow<Map<String, Boolean>> = _detailConsent

    /** 教师端：当前管理的班级及其成员/邀请码/统计/作业。 */
    private val _managedClass = MutableStateFlow<SchoolClass?>(null)
    val managedClass: StateFlow<SchoolClass?> = _managedClass

    private val _classMembers = MutableStateFlow<List<ClassMember>>(emptyList())
    val classMembers: StateFlow<List<ClassMember>> = _classMembers

    private val _classInvites = MutableStateFlow<List<Invite>>(emptyList())
    val classInvites: StateFlow<List<Invite>> = _classInvites

    private val _orgInvites = MutableStateFlow<List<Invite>>(emptyList())
    val orgInvites: StateFlow<List<Invite>> = _orgInvites

    private val _classStats = MutableStateFlow<ClassStats?>(null)
    val classStats: StateFlow<ClassStats?> = _classStats

    private val _classAssignments = MutableStateFlow<List<Assignment>>(emptyList())
    val classAssignments: StateFlow<List<Assignment>> = _classAssignments

    private val _assignmentDetail = MutableStateFlow<Assignment?>(null)
    val assignmentDetail: StateFlow<Assignment?> = _assignmentDetail

    fun openClasses() {
        navigate(Screen.Classes)
        refreshClasses()
    }

    suspend fun listMyClasses(): List<SchoolClass> = repo.classes()

    /** 组织/班级/我的作业三者互不依赖：单项失败不影响其余（如未启用班级服务时仍可进入页面）。 */
    fun refreshClasses() = run("加载班级失败") {
        _orgs.value = runCatching { repo.orgs() }.onFailure { if (it is CancellationException) throw it }.getOrDefault(_orgs.value)
        _classes.value = repo.classes()
        _myAssignments.value = runCatching { repo.myAssignments() }.onFailure { if (it is CancellationException) throw it }.getOrDefault(_myAssignments.value)
        loadOwnConsents()
    }

    fun previewInvite(rawCode: String) {
        val code = normalizeInviteCode(rawCode)
        if (code == null) {
            _error.value = "邀请码为 8 位字母或数字"
            return
        }
        run("查询邀请码失败") {
            _notice.value = null
            _invitePreview.value = null
            _invitePreview.value = repo.previewInvite(code)
        }
    }

    fun clearInvitePreview() {
        _invitePreview.value = null
    }

    /** 加入班级：学生码必须 consent=true（界面强制勾选，此处二次兜底）。 */
    fun joinClass(rawCode: String, consent: Boolean) {
        val code = normalizeInviteCode(rawCode) ?: run { _error.value = "邀请码为 8 位字母或数字"; return }
        if (!canJoin(_invitePreview.value, consent)) {
            _error.value = "请先查看邀请码信息并同意共享学习统计"
            return
        }
        run("加入失败") {
            repo.joinByInvite(code, consent)
            _invitePreview.value = null
            _notice.value = "已加入"
            refreshClassData()
        }
    }

    private suspend fun refreshClassData() {
        _orgs.value = runCatching { repo.orgs() }.getOrDefault(_orgs.value)
        _classes.value = repo.classes()
        _myAssignments.value = runCatching { repo.myAssignments() }.getOrDefault(_myAssignments.value)
        loadOwnConsents()
    }

    /** 以班级对象自带的 my_share_mistake_detail 初始化开关（学生无权调用成员列表，不再请求）。 */
    private fun loadOwnConsents() {
        val own = _classes.value.filter { it.myRole == com.mathmistake.shared.model.OrgRole.STUDENT }
        if (own.isEmpty()) return
        _detailConsent.update { it + own.associate { c -> c.id to c.myShareMistakeDetail } }
    }

    fun leaveClass(classId: String) = run("退出班级失败") {
        repo.leaveClass(classId)
        _detailConsent.update { it - classId }
        if (_managedClass.value?.id == classId) closeManagedClass()
        _notice.value = "已退出班级，统计共享已撤销"
        refreshClassData()
    }

    fun setMistakeDetailConsent(classId: String, share: Boolean) = run("设置失败") {
        val member = repo.setMistakeDetailConsent(classId, share)
        _detailConsent.update { it + (classId to member.shareMistakeDetail) }
    }

    fun createOrg(name: String, orgType: String) = run("创建机构失败") {
        require(name.isNotBlank()) { "请输入机构名称" }
        repo.createOrg(name.trim(), orgType)
        _notice.value = "机构已创建"
        refreshClassData()
    }

    fun createClass(orgId: String, name: String, gradeText: String, subjectId: Int?) = run("创建班级失败") {
        require(name.isNotBlank()) { "请输入班级名称" }
        val grade = gradeText.trim().takeIf { it.isNotEmpty() }?.let { it.toIntOrNull()?.takeIf { g -> g in 1..12 } ?: error("年级应为 1-12") }
        repo.createClass(orgId, name.trim(), grade, subjectId)
        _notice.value = "班级已创建"
        refreshClassData()
    }

    /** 进入班级管理（教师/管理员）：并行加载成员、邀请码、统计、作业，单项失败不影响其余。 */
    fun openManagedClass(c: SchoolClass): Job {
        _managedClass.value = c
        _classMembers.value = emptyList()
        _classInvites.value = emptyList()
        _orgInvites.value = emptyList()
        _classStats.value = null
        _classAssignments.value = emptyList()
        _assignmentDetail.value = null
        return run("加载班级管理数据失败") {
            val isAdmin = _orgs.value.any { it.id == c.orgId && it.myRole == com.mathmistake.shared.model.OrgRole.ORG_ADMIN }
            _classMembers.value = runCatching { repo.classMembers(c.id) }.onFailure { if (it is CancellationException) throw it }.getOrDefault(emptyList())
            _classInvites.value = runCatching { repo.classInvites(c.id) }.onFailure { if (it is CancellationException) throw it }.getOrDefault(emptyList())
            if (isAdmin) _orgInvites.value = runCatching { repo.orgInvites(c.orgId) }.onFailure { if (it is CancellationException) throw it }.getOrDefault(emptyList())
            _classStats.value = runCatching { repo.classStats(c.id, null) }.onFailure { if (it is CancellationException) throw it }.getOrNull()
            _classAssignments.value = runCatching { repo.classAssignments(c.id) }.onFailure { if (it is CancellationException) throw it }.getOrDefault(emptyList())
        }
    }

    fun closeManagedClass() {
        _managedClass.value = null
        _classMembers.value = emptyList()
        _classInvites.value = emptyList()
        _orgInvites.value = emptyList()
        _classStats.value = null
        _classAssignments.value = emptyList()
        _assignmentDetail.value = null
    }

    fun loadClassStats(days: Int) {
        val id = _managedClass.value?.id ?: return
        run("加载班级统计失败") { _classStats.value = repo.classStats(id, days) }
    }

    fun createClassInvite(role: String, maxUsesText: String, hoursText: String) {
        val id = _managedClass.value?.id ?: return
        val maxUses = parseOptionalPositive(maxUsesText) ?: run { _error.value = "使用次数需为正整数"; return }
        val hours = parseOptionalPositive(hoursText, max = 2160) ?: run { _error.value = "有效期需为 1-2160 小时"; return }
        run("创建邀请码失败") {
            repo.createClassInvite(id, role, maxUses.value, hours.value)
            _classInvites.value = repo.classInvites(id)
        }
    }

    fun createOrgTeacherInvite(maxUsesText: String, hoursText: String) {
        val orgId = _managedClass.value?.orgId ?: return
        val maxUses = parseOptionalPositive(maxUsesText) ?: run { _error.value = "使用次数需为正整数"; return }
        val hours = parseOptionalPositive(hoursText, max = 2160) ?: run { _error.value = "有效期需为 1-2160 小时"; return }
        run("创建教师邀请码失败") {
            repo.createOrgInvite(orgId, maxUses.value, hours.value)
            _orgInvites.value = repo.orgInvites(orgId)
        }
    }

    fun revokeInvite(inviteId: String) {
        val c = _managedClass.value ?: return
        run("撤销邀请码失败") {
            repo.revokeInvite(inviteId)
            _classInvites.value = repo.classInvites(c.id)
            if (_orgInvites.value.isNotEmpty()) _orgInvites.value = repo.orgInvites(c.orgId)
        }
    }

    fun removeClassMember(userId: String) {
        val id = _managedClass.value?.id ?: return
        run("移除成员失败") {
            repo.removeClassMember(id, userId)
            _classMembers.value = repo.classMembers(id)
        }
    }

    fun createAssignment(
        title: String,
        kpId: Long?,
        perMistakeText: String,
        timeLimitMinText: String,
        dueEpochSec: Long? = null,
        reminderOffsets: List<Int>? = null,
    ) {
        val c = _managedClass.value ?: return
        if (title.isBlank()) { _error.value = "请输入作业标题"; return }
        if (kpId == null) { _error.value = "请选择知识点"; return }
        val per = perMistakeText.trim().toIntOrNull()?.takeIf { it in 1..5 } ?: run { _error.value = "每道错题出题数应为 1-5"; return }
        val limit = parseOptionalPositive(timeLimitMinText) ?: run { _error.value = "限时需为正整数（分钟）"; return }
        // 无截止不带偏移（服务端 400）；有截止且未填偏移时省略字段，沿用服务端默认 [24]
        if (dueEpochSec != null) validateDueEpoch(dueEpochSec, currentEpochSec())?.let { _error.value = it; return }
        val dueAt = dueEpochSec?.let { UtcTime.formatEpochSec(it) }
        val offsets = if (dueAt == null) null else reminderOffsets
        run("布置作业失败") {
            val created = repo.createAssignment(
                c.id,
                CreateAssignmentRequest(
                    title = title.trim(), kpId = kpId, perMistake = per, timeLimitS = limit.value?.let { it * 60 },
                    dueAt = dueAt, reminderOffsetsHours = offsets,
                ),
            )
            _classAssignments.value = repo.classAssignments(c.id)
            _assignmentDetail.value = created
        }
    }

    fun openAssignment(id: String) = run("加载作业详情失败") {
        _assignmentDetail.value = repo.assignment(id)
    }

    fun closeAssignment() {
        _assignmentDetail.value = null
    }

    fun withdrawAssignment(id: String) = run("撤回作业失败") {
        _assignmentDetail.value = repo.withdrawAssignment(id)
        _managedClass.value?.let { _classAssignments.value = repo.classAssignments(it.id) }
        _notice.value = "作业已撤回"
    }

    fun redispatchAssignment(id: String) = run("重新派发失败") {
        _assignmentDetail.value = repo.redispatchAssignment(id)
        _managedClass.value?.let { _classAssignments.value = repo.classAssignments(it.id) }
    }

    /** 学生打开作业对应的练习集（复用现有练习流：套卷详情/答题/成绩单）。 */
    fun openAssignmentPractice(a: Assignment) {
        val setId = myRow(a)?.practiceSetId?.takeIf { it.isNotBlank() } ?: run { _error.value = "该作业暂无练习集"; return }
        navigate(Screen.Practice)
        openPracticeSet(setId)
    }

    fun dismissNotice() {
        _notice.value = null
    }

    private fun resetClassState() {
        _orgs.value = emptyList()
        _classes.value = emptyList()
        _myAssignments.value = emptyList()
        _invitePreview.value = null
        _notice.value = null
        _detailConsent.value = emptyMap()
        closeManagedClass()
    }

    // ========== profile（在线 REST，users 域）==========

    private val _profile = MutableStateFlow<User?>(null)
    val profile: StateFlow<User?> = _profile

    fun openProfile() {
        navigate(Screen.Profile)
        refreshProfile()
    }

    private val _notificationPrefs = MutableStateFlow<NotificationPreferences?>(null)
    val notificationPrefs: StateFlow<NotificationPreferences?> = _notificationPrefs

    private val _notificationNotice = MutableStateFlow<String?>(null)
    val notificationNotice: StateFlow<String?> = _notificationNotice

    fun openNotificationSettings() {
        navigate(Screen.Notifications)
        _notificationNotice.value = null
        run("加载通知偏好失败") { _notificationPrefs.value = repo.notificationPreferences() }
    }

    /** PUT 整体替换；校验失败直接提示，不发请求。 */
    fun saveNotificationPreferences(request: Parsed<NotificationPreferencesRequest>) {
        val body = request.value
        if (body == null) {
            _error.value = request.error
            return
        }
        run("保存通知偏好失败") {
            _notificationPrefs.value = repo.updateNotificationPreferences(body)
            _notificationNotice.value = "已保存"
        }
    }

    private val _assignmentNotice = MutableStateFlow<String?>(null)

    /** 催交/编辑结果提示（一次性）。 */
    val assignmentNotice: StateFlow<String?> = _assignmentNotice

    fun clearAssignmentNotice() {
        _assignmentNotice.value = null
    }

    /** 编辑截止与提醒：dueChanged=false 时不发 due_at；clearDue 显式清除。 */
    fun updateAssignmentSchedule(id: String, dueEpochSec: Long?, clearDue: Boolean, offsets: List<Int>?) =
        run("保存截止与提醒失败") {
            if (dueEpochSec != null) validateDueEpoch(dueEpochSec, currentEpochSec())?.let { throw IllegalArgumentException(it) }
            val dueAt = dueEpochSec?.let { UtcTime.formatEpochSec(it) }
            val updated = repo.patchAssignment(id, dueAt, clearDue, offsets)
            _assignmentDetail.value = updated
            _managedClass.value?.let { _classAssignments.value = repo.classAssignments(it.id) }
            _assignmentNotice.value = "已更新截止与提醒"
        }

    /** 一键催交：notified=0 提示没有未完成学生。 */
    fun nudgeAssignment(id: String) = run("催交失败") {
        _assignmentNotice.value = nudgeResultMessage(repo.nudgeAssignment(id).notified)
    }

    fun refreshProfile() = run("加载个人资料失败") { _profile.value = repo.profile() }

    fun saveProfile(nickname: String, gradeText: String) =
        when (val v = validateProfile(nickname, gradeText)) {
            is ProfileValidation.Invalid -> { _error.value = v.message; null }
            is ProfileValidation.Valid -> run("保存个人资料失败") {
                _profile.value = repo.updateProfile(v.input.nickname, v.input.grade)
            }
        }

    // ========== export（在线 REST，openapi.yaml export 域）==========

    /** 刷新导出历史；存在 PENDING/RENDERING 任务时启动列表轮询（每 2.5s，直至全部终态）。 */
    fun refreshExports() = run("加载导出历史失败") {
        _exports.value = repo.exports().items
        if (_exports.value.any(::isExportActive)) startExportsPolling()
    }

    /**
     * 创建导出任务（WORKBOOK 错题本 / RETEST_PAPER 再测试卷；202 异步渲染）：
     * 筛选全可选（学科/知识点/掌握度/日期范围，组装见 ExportFilterInput.kt 纯函数，
     * 全缺省 = 不带 filters 不限制）；成功后刷新历史并启动轮询，
     * PENDING/RENDERING 由列表轮询推进状态。
     */
    fun createExport(
        type: String,
        subjectId: Int?,
        kpIds: List<Long>,
        mastery: List<String>,
        dateFrom: String,
        dateTo: String,
        includeAnswers: Boolean,
        shuffle: Boolean,
    ) =
        run("创建导出任务失败") {
            repo.createExport(
                CreateExportRequest(
                    type = type,
                    filters = buildExportFilters(subjectId, kpIds, mastery, dateFrom, dateTo),
                    options = ExportOptions(includeAnswers = includeAnswers, shuffle = shuffle),
                ),
            )
            _exports.value = repo.exports().items
            startExportsPolling()
        }

    private fun isExportActive(job: ExportJob): Boolean =
        job.status == ExportStatus.PENDING || job.status == ExportStatus.RENDERING

    private var exportsPollJob: Job? = null

    /** 导出列表轮询（PENDING/RENDERING 状态推进）；轮询不打 busy，失败仅记 error。最多 POLL_MAX_ATTEMPTS 次，超时提示手动刷新。 */
    private fun startExportsPolling() {
        if (exportsPollJob?.isActive == true) return
        exportsPollJob = scope.launch {
            var attempts = 0
            while (isActive) {
                if (attempts >= POLL_MAX_ATTEMPTS) {
                    _error.value = "导出渲染等待超时，请稍后手动刷新"
                    break
                }
                attempts++
                delay(EXPORT_POLL_INTERVAL_MS)
                val jobs = runCatching { repo.exports().items }
                    .onFailure {
                        if (it is CancellationException) throw it
                        _error.value = "刷新导出历史失败: ${it.message}"
                    }
                    .getOrNull() ?: break
                _exports.value = jobs
                if (jobs.none(::isExportActive)) break
            }
        }
    }

    fun launch(errorPrefix: String, block: suspend () -> Unit): Job = run(errorPrefix, block)

    private fun run(errorPrefix: String, block: suspend () -> Unit): Job =
        scope.launch {
            _busyCount.update { it + 1 }
            _error.value = null
            try {
                block()
            } catch (e: CancellationException) {
                throw e // 协程取消不吞：不记 error，正常传播
            } catch (e: Exception) {
                _error.value = "$errorPrefix: ${friendlyApiError(e) ?: e.message}"
            } finally {
                _busyCount.update { (it - 1).coerceAtLeast(0) }
            }
        }

    private companion object {
        /** 练习套卷 GENERATING 状态轮询间隔（2.5s，任务要求 2-3s）。 */
        const val PRACTICE_POLL_INTERVAL_MS = 2_500L

        /** 导出任务 PENDING/RENDERING 状态轮询间隔（2.5s，与练习域一致）。 */
        const val EXPORT_POLL_INTERVAL_MS = 2_500L

        /** 轮询最大次数（2.5s × 120 ≈ 5min）：超过即停止并提示手动刷新，防无限轮询耗电/耗流量。 */
        const val POLL_MAX_ATTEMPTS = 120

    }
}
