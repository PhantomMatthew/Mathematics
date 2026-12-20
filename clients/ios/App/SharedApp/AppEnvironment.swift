import Foundation
import ExercitareClientCore

/// 依赖注入容器（ARCHITECTURE.md §4.1：UI → Domain → Data 单向依赖）。
/// 视图只依赖这里的协议，预览/单测注入 mock，生产注入真实实现。
///
/// 接线说明：
/// - 生产环境见 LiveServices.swift 的 `AppEnvironment.live`：
///   APIClient（网关）+ GRDBLocalStore（SQLite SSOT）+ AuthSession（Keychain token）
///   + SyncScheduler（启动/前台/30s 防抖/后台任务）。
/// - 启动流程：access 有效直接进首页；refresh 有效时 RootView 先展示恢复进度，
///   静默刷新成功后进首页，失败再回登录页。
final class AppEnvironment: ObservableObject {
    let auth: AuthService
    let review: ReviewService
    let mistakes: MistakeService
    let tags: TagService
    let knowledge: KnowledgeService
    let deadLetters: DeadLetterService
    let capture: CaptureService
    let practice: PracticeService
    let stats: StatsService
    let export: ExportService
    let pushTokens: PushTokenService
    let profile: ProfileService
    let sync: SyncTriggerService
    /// 班级/教师端（在线 REST，不属于 sync SSOT）
    let org: OrgService
    var notebook: (any NotebookService)?
    /// 端侧文字识别（Vision，录入页即时预览；只作预览不写库/不同步，服务端 OCR 权威）
    let onDeviceOCR: OnDeviceTextRecognizing
    /// 生产环境的同步调度器（iOS 端注册 BGTaskScheduler 用；mock 环境为 nil）
    let syncScheduler: SyncScheduler?
    /// 登出清理（生产为 SignOutCoordinator：手动登出与会话失效自动登出共用；
    /// mock 环境为 nil，logout() 仅翻转登录态）
    let signOut: SignOutCoordinator?

    /// 登录状态（登录成功后切换根视图）
    @Published private(set) var isLoggedIn: Bool
    @Published private(set) var isRestoringSession: Bool
    @Published private(set) var syncErrorMessage: String?
    /// 当前选中的主 Tab（macOS 菜单/快捷键切换 tab 的共享通道；iOS 侧仅作 TabView 绑定）
    @Published var selectedTab: MainTab = .review
    /// 「我的作业」请求打开的练习集（PracticeView 消费后清空）
    @Published var pendingPracticeSetID: UUID?
    /// 推送深链请求打开的班级/教师作业页（设置 sheet 内消费）
    @Published var pendingClassRoute: PushRoute?
    @MainActor @Published var focusSession: FocusSession?
    @MainActor @Published var focusRevision = 0
    @MainActor
    func restoreFocus() async {
        guard isLoggedIn, let notebook, let scope = await notebook.notebookScope() else { return }
        if let focusSession, await focusSession.validateScope() { return }
        let session = FocusSession(deviceID: DeviceID.current.uuidString.lowercased(), send: { path, method, body in
            try await notebook.scopedNotebookRequest(path: path, method: method, body: body, scope: scope)
        }, sameAccount: { await notebook.notebookScope() == scope })
        focusSession = session
        try? await session.reload()
    }
    private let sessionRestorer: (@Sendable () async -> Bool)?

    init(auth: AuthService, review: ReviewService, mistakes: MistakeService, tags: TagService, knowledge: KnowledgeService, deadLetters: DeadLetterService, capture: CaptureService, practice: PracticeService, stats: StatsService, export: ExportService, pushTokens: PushTokenService, profile: ProfileService, sync: SyncTriggerService, onDeviceOCR: OnDeviceTextRecognizing, org: OrgService = UnavailableOrgService(), isLoggedIn: Bool = false, syncScheduler: SyncScheduler? = nil, signOut: SignOutCoordinator? = nil, sessionRestorer: (@Sendable () async -> Bool)? = nil) {
        self.auth = auth
        self.review = review
        self.mistakes = mistakes
        self.tags = tags
        self.knowledge = knowledge
        self.deadLetters = deadLetters
        self.capture = capture
        self.practice = practice
        self.stats = stats
        self.export = export
        self.pushTokens = pushTokens
        self.profile = profile
        self.sync = sync
        self.onDeviceOCR = onDeviceOCR
        self.org = org
        self.isLoggedIn = isLoggedIn
        self.isRestoringSession = sessionRestorer != nil
        self.syncScheduler = syncScheduler
        self.signOut = signOut
        self.sessionRestorer = sessionRestorer
    }

    @MainActor
    func restoreSession() async {
        guard isRestoringSession, let sessionRestorer else { return }
        let restored = await sessionRestorer()
        guard !Task.isCancelled else { return }
        isLoggedIn = restored
        isRestoringSession = false
    }

    @MainActor
    func didLogin() {
        isRestoringSession = false
        syncErrorMessage = nil
        isLoggedIn = true
    }

    /// 登出完成（手动或会话失效自动登出）：回登录页
    @MainActor
    func didSignOut() {
        focusSession?.invalidate(); focusSession = nil
        isRestoringSession = false
        syncErrorMessage = nil
        isLoggedIn = false
        pendingPracticeSetID = nil
        pendingClassRoute = nil
        knowledge.resetSession()
    }

    /// 作业推送深链：练习集 → 练习 Tab；教师作业/班级 → 设置内班级页；无法解析回首页。
    /// 未登录时暂存，登录后由对应页面消费；登出清空。
    @MainActor
    func handlePush(_ route: PushRoute) {
        switch route {
        case .practiceSet(let id):
            openPractice(setID: id)
        case .classAssignment, .classes:
            pendingClassRoute = route
            selectedTab = .review
        case .home:
            selectedTab = .review
        }
    }

    /// 从作业进入既有练习流程
    @MainActor
    func openPractice(setID: UUID) {
        pendingPracticeSetID = setID
        selectedTab = .practice
    }

    @MainActor
    func setSyncError(_ message: String?) {
        syncErrorMessage = message
    }

    @MainActor
    func retrySync() {
        guard syncErrorMessage != nil else { return }
        syncErrorMessage = nil
        Task { await sync.syncNow() }
    }

    /// 手动登出（设置页「退出登录」）：清理完成后经 SignOutCoordinator 回调翻转登录态
    @MainActor
    func deleteAccount() async throws {
        guard let signOut else { throw URLError(.unsupportedURL) }
        try await signOut.deleteAccount()
    }

    @MainActor
    func logout() {
        focusSession?.invalidate(); focusSession = nil
        guard let signOut else {
            isLoggedIn = false
            return
        }
        Task { await signOut.manualLogout() }
    }
}

// MARK: - 服务协议（视图层仅依赖这些接口）

/// 主 Tab 标识（与 RootView 的 TabView 一一对应；macOS 菜单/快捷键经此切换）
enum MainTab: Hashable {
    case review
    case mistakes
    case capture
    case practice
    case competition
    case knowledge
    case stats
    case export
}

/// 认证：手机号 + 验证码（openapi.yaml /auth/*）
protocol AuthService: Sendable {
    func previewLearnerHandoff(code: String) async throws -> JSONValue
    func learnerLogin(credentials: JSONValue) async throws
    /// 发送短信验证码（60s 重发间隔）
    func sendCode(phone: String) async throws
    /// 验证码登录（未注册自动注册）。
    /// confirmRestore：收到 409 ACCOUNT_COOLING（注销冷静期）后由用户确认恢复，
    /// 以同一验证码置 true 重试（冷静期信号不消费验证码）。
    func login(phone: String, code: String, confirmRestore: Bool) async throws
}

extension AuthService {
    func previewLearnerHandoff(code: String) async throws -> JSONValue {
        throw NotebookInput.InputError.invalid("此环境未配置独立学习账号服务")
    }
    func learnerLogin(credentials: JSONValue) async throws {
        throw NotebookInput.InputError.invalid("此环境未配置独立学习账号服务")
    }
    /// 常规登录入口（不确认恢复，保持既有调用点不变）
    func login(phone: String, code: String) async throws {
        try await login(phone: phone, code: code, confirmRestore: false)
    }
}

/// 今日复习：离线优先——队列由本地库生成（算法与服务端一致，openapi.yaml /review/today 注释），
/// 评分先落本地 ReviewLog（PENDING），在线时经 sync 上行（append-only）。
protocol ReviewService: Sendable {
    func todayQueue() async throws -> [TodayReviewItem]
    /// 提交自评结果；返回更新后的算法状态（本地即时计算，服务端权威结果随后 sync 下行）
    func submit(planID: UUID, mistakeID: UUID, grade: Grade) async throws -> ReviewEngine.State
}

/// 错题查询：浏览、题干/解析搜索和组合筛选均走本地库（§9.3 断网可用）。
/// 编辑为离线优先：本地库回写 + update mutation 入队（openapi 无 PATCH /mistakes，
/// 不打 REST；上行由 SyncScheduler 30s 防抖驱动，冲突按 §6.3 收敛）。
protocol MistakeService: Sendable {
    /// 错题列表；tagID 非空时按标签筛选（本地过滤：mistakes payload 的 tag_ids）
    func list(tagID: UUID?) async throws -> [Mistake]
    /// 按 id 重读本地错题（编辑后即时刷新；本地库 SSOT）
    func detail(id: UUID) async throws -> Mistake?
    /// 本地编辑落库 + op=update mutation 入队（PENDING）；返回落库后的错题
    func update(_ mistake: Mistake) async throws -> Mistake
    /// 手动新建：本地落库 + op=create mutation 入队
    func create(subjectID: Int, content: MistakeContent, difficulty: Int, kpIDs: [Int64], tagIDs: [UUID]) async throws -> Mistake
    /// 本地 tombstone + op=delete mutation 入队
    func delete(id: UUID) async throws
    /// 历史版本：冲突时被覆盖的本地快照（local_snapshots，保留 7 天，§6.3），倒序只读
    func snapshots(mistakeID: UUID) async throws -> [LocalSnapshot]
    /// 批量操作（≤100）：本地落库 + mutation 入队，离线可用；逐项结果，部分成功不抛错
    func batch(ids: [UUID], action: MistakeBatchAction) async throws -> MistakeBatchResult
}

extension MistakeService {
    /// 无筛选的默认入口（保持既有调用点不变）
    func list() async throws -> [Mistake] { try await list(tagID: nil) }
}

/// 自由标签：user_data 域一等实体（SYNC_PROTOCOL.md §7），离线优先——
/// 浏览/管理走本地库（§9.3 断网可用）；增/改/删本地落库 PENDING + mutation 入队
/// （entity_type="tag"，payload 对齐服务端 tagPayload {name,type,sort_order}），
/// 上行由 SyncScheduler 30s 防抖驱动，冲突按 §6.3 收敛。
/// 系统预置标签（user_id IS NULL 下行而来）只读：客户端不可改/删。
protocol TagService: Sendable {
    /// 全部标签（系统预置 + 自定义），按 sort_order + name 排序
    func list() async throws -> [Tag]
    /// 新建自定义标签（名称 1-30 字符，服务端 VARCHAR(30)）；返回落库后的 Tag（PENDING）
    @discardableResult
    func create(name: String) async throws -> Tag
    /// 重命名（仅自定义标签；系统预置调用会被拒绝）
    func rename(id: UUID, name: String) async throws
    /// 删除（仅自定义标签）；错题上的引用由服务端 mistake_tags 关联语义处理，
    /// 本地错题列表经下次下行对齐
    func delete(id: UUID) async throws
}

/// 知识体系：catalog 域仅下行（§7），学科 + 知识点树读本地库（断网可用，§9.3）。
/// 染色为本地降级版（mistakes 的 kp_ids + mastery 统计）；服务端 GetTree 的染色是权威。
protocol KnowledgeService: Sendable {
    /// 学科 → 知识点树
    func forest() async throws -> [SubjectTree]
    /// 染色统计：kp_id → 错题数/未掌握数
    func overlayStats() async throws -> [Int64: KnowledgeOverlayStat]
    /// 知识点关联边（本地 catalog，断网可用；用于网络图）
    func knowledgeEdges() async throws -> [KnowledgeEdge]
    /// 以下三项为在线权威数据，失败时由 UI 提示重试
    func knowledgePoint(id: Int64) async throws -> KnowledgePointDetail
    func knowledgeLineage(id: Int64) async throws -> KnowledgeLineage
    func knowledgeDiagnosis(id: Int64) async throws -> KnowledgeDiagnosis
    /// 教材版本列表 + 当前选择（在线；GET /knowledge/curricula）
    func curricula() async throws -> CurriculaOverview
    /// 切换某学科教材版本（curriculumID=0 清除选择＝显示全部）；成功后树过滤随之更新
    func selectCurriculum(subjectID: Int, curriculumID: Int) async throws
    /// 其他教材版本的对应知识点（在线优先，失败回落本地 kp_mappings）
    func mappings(id: Int64) async throws -> KnowledgePointMappings
    /// 登出时清理内存缓存
    func resetSession()
}

extension KnowledgeService {
    func resetSession() {}
    func knowledgeEdges() async throws -> [KnowledgeEdge] { [] }
}

/// 班级/教师端（openapi.yaml /orgs /classes /invites /assignments /me/assignments）。
/// 仅在线；APIClient 直接满足该协议。未接线（预览）环境抛离线错误。
protocol OrgService: Sendable {
    func listMyOrgs() async throws -> [Org]
    func createOrg(name: String, orgType: String?) async throws -> Org
    func listMyClasses() async throws -> [SchoolClass]
    func createClass(orgID: String, name: String, grade: Int?, subjectID: Int?) async throws -> SchoolClass
    func listClassMembers(classID: String, role: String?) async throws -> [OrgMember]
    func removeClassMember(classID: String, userID: String) async throws
    func leaveClass(id: String) async throws
    func setMistakeDetailConsent(classID: String, share: Bool) async throws -> OrgMember
    func createClassInvite(classID: String, role: String, maxUses: Int?, expiresInHours: Int?) async throws -> Invite
    func listClassInvites(classID: String) async throws -> [Invite]
    func revokeInvite(id: String) async throws -> Invite
    func previewInvite(code: String) async throws -> InvitePreview
    func joinInvite(code: String, consent: Bool?) async throws -> JoinResult
    func getClassStats(classID: String, days: Int?, subjectID: Int?, top: Int?) async throws -> ClassStats
    func createAssignment(classID: String, _ body: CreateAssignmentRequest) async throws -> Assignment
    func listAssignments(classID: String) async throws -> [Assignment]
    func getAssignment(id: String) async throws -> Assignment
    func redispatchAssignment(id: String) async throws -> Assignment
    func withdrawAssignment(id: String) async throws -> Assignment
    func updateAssignment(id: String, _ body: UpdateAssignmentRequest) async throws -> Assignment
    func nudgeAssignment(id: String) async throws -> NudgeResult
    func getNotificationPreferences() async throws -> NotificationPreferences
    func putNotificationPreferences(_ prefs: NotificationPreferences) async throws -> NotificationPreferences
    func listMyAssignments() async throws -> [Assignment]
}

struct UnavailableOrgService: OrgService {
    private var offline: Error { URLError(.notConnectedToInternet) }
    func listMyOrgs() async throws -> [Org] { throw offline }
    func createOrg(name: String, orgType: String?) async throws -> Org { throw offline }
    func listMyClasses() async throws -> [SchoolClass] { throw offline }
    func createClass(orgID: String, name: String, grade: Int?, subjectID: Int?) async throws -> SchoolClass { throw offline }
    func listClassMembers(classID: String, role: String?) async throws -> [OrgMember] { throw offline }
    func removeClassMember(classID: String, userID: String) async throws { throw offline }
    func leaveClass(id: String) async throws { throw offline }
    func setMistakeDetailConsent(classID: String, share: Bool) async throws -> OrgMember { throw offline }
    func createClassInvite(classID: String, role: String, maxUses: Int?, expiresInHours: Int?) async throws -> Invite { throw offline }
    func listClassInvites(classID: String) async throws -> [Invite] { throw offline }
    func revokeInvite(id: String) async throws -> Invite { throw offline }
    func previewInvite(code: String) async throws -> InvitePreview { throw offline }
    func joinInvite(code: String, consent: Bool?) async throws -> JoinResult { throw offline }
    func getClassStats(classID: String, days: Int?, subjectID: Int?, top: Int?) async throws -> ClassStats { throw offline }
    func createAssignment(classID: String, _ body: CreateAssignmentRequest) async throws -> Assignment { throw offline }
    func listAssignments(classID: String) async throws -> [Assignment] { throw offline }
    func getAssignment(id: String) async throws -> Assignment { throw offline }
    func redispatchAssignment(id: String) async throws -> Assignment { throw offline }
    func withdrawAssignment(id: String) async throws -> Assignment { throw offline }
    func updateAssignment(id: String, _ body: UpdateAssignmentRequest) async throws -> Assignment { throw offline }
    func nudgeAssignment(id: String) async throws -> NudgeResult { throw offline }
    func getNotificationPreferences() async throws -> NotificationPreferences { throw offline }
    func putNotificationPreferences(_ prefs: NotificationPreferences) async throws -> NotificationPreferences { throw offline }
    func listMyAssignments() async throws -> [Assignment] { throw offline }
}

/// 学习统计：在线聚合总览、薄弱知识点与趋势（openapi.yaml /stats/*）。
protocol StatsService: Sendable {
    /// 学科筛选只影响薄弱与趋势，总览始终为全局口径
    func snapshot(subjectID: Int?, range: StatsRange) async throws -> StatsSnapshot
}

/// 死信（§9.2）：push 失败的 mutation（本地记 DEAD）列表 + 手动重试/丢弃。
protocol DeadLetterService: Sendable {
    func list() async throws -> [DeadMutation]
    /// DEAD → PENDING，等下轮 push
    func retry(_ mutationID: UUID) async throws
    /// 删除队列条目，放弃上行（分歧由后续下行按 §6 收敛）
    func discard(_ mutationID: UUID) async throws
}

/// 录入（ARCHITECTURE.md §4.2 Capture 模块）：
/// STS 直传（openapi.yaml /uploads/sts）→ 本地错题落库 PENDING 入队（离线优先，§4.1）
/// → OCR 结果经 sync 下行回写 → 确认/修正（/mistakes/{id}/confirm-ocr，在线动作）。
protocol CaptureService: Sendable {
    /// 申请凭证并直传图片（两步合一，视图不感知凭证细节）；返回 object_key
    /// （错题 content.images 引用它，服务端 OCR 按它取图）
    func uploadImage(data: Data, fileExt: String, contentType: String) async throws -> String
    /// 本地错题落库 + mutation 入队（PENDING）；返回本地 Mistake（ocr_status=NONE）。
    /// difficulty 为录入时标注的难度 1-5（随 payload 同步，Android 端同一语义）
    func createLocalMistake(subjectID: Int, difficulty: Int, objectKey: String) async throws -> Mistake
    /// 按 id 重读本地错题（OCR 状态轮询：syncNow 后调用）
    func mistake(id: UUID) async throws -> Mistake?
    /// 确认/放弃 OCR 结果（在线动作）；成功后本地回写 content/ocr_status 并标 SYNCED
    /// （confirm 非本地编辑，不入上行队列，不破坏同步语义）
    func confirmOCR(id: UUID, content: MistakeContent, kpIDs: [Int64], accepted: Bool) async throws -> Mistake
}

protocol SheetCaptureService: Sendable {
    func createSheetMistake(id: UUID, subjectID: Int, crop: Data, original: Data,
                            originalExtension: String, originalContentType: String) async throws -> Mistake
}

/// 练习（ARCHITECTURE.md §4.2 Practice 模块）：均为即时 REST 调用（openapi.yaml /practice/*）。
/// 创建套卷异步生成（202 → GENERATING），客户端轮询答题视图直到 READY/IN_PROGRESS；
/// 交卷后主观题进 LLM 判分队列（is_correct=null），最终结果经 sync 下行（§7）。
protocol PracticeService: Sendable {
    /// 创建套卷：MANUAL 需 mistakeIDs，KP 需 kpID；perMistake 1-5（默认 2）；timeLimitS 计时秒数（nil 不限时）
    func createSet(source: PracticeSet.Source, mistakeIDs: [UUID]?, kpID: Int64?, perMistake: Int?, timeLimitS: Int?) async throws -> CreatePracticeSetResult
    /// 套卷历史（CursorPage 分页）
    func listSets(cursor: String?) async throws -> PracticeSetPage
    /// 答题视图（GENERATING 时用于轮询；READY/IN_PROGRESS 可答题）
    func set(id: UUID) async throws -> PracticeSetDetail
    /// 交卷
    func submitAnswers(setID: UUID, answers: [PracticeAnswerSheet.Answer]) async throws -> PracticeSubmitResult
    /// 成绩单
    func result(setID: UUID) async throws -> PracticeResult
    func reportProblem(problemID: UUID, reason: String, categories: [PracticeProblemReport.Category]) async throws
    /// 答错变式题转错题（经 sync 下行入本地库）
    func itemToMistake(itemID: UUID) async throws -> Mistake
}

/// 导出（openapi.yaml /exports）：错题本/再测试卷 PDF 异步渲染——
/// 创建 202 受理（PENDING）→ 轮询任务至 DONE/FAILED → DONE 的 download_url
/// 是对象存储预签名 GET（1 小时有效），免 Bearer 直接打开（含 X-Amz-Signature
/// 的 URL 带双鉴权会被 S3 拒）；local dev 模式下可能是服务器本地文件路径，
/// 此时 UI 显示路径文本提示而非打开。
protocol ExportService: Sendable {
    /// 创建导出任务；filters nil（或全空）表示不限制（全部学科/知识点/掌握度/日期）
    func create(type: ExportType, filters: ExportFilters?, includeAnswers: Bool, shuffle: Bool, questionLimit: Int?) async throws -> CreateExportResult
    /// 导出历史（CursorPage 分页）
    func list(cursor: String?) async throws -> ExportJobPage
    /// 任务状态轮询（PENDING/RENDERING → DONE/FAILED）
    func job(id: UUID) async throws -> ExportJob
}

protocol ProfileService: Sendable {
    func load() async throws -> User
    func update(nickname: String, grade: Int) async throws -> User
}

protocol PushTokenService: Sendable {
    func register(deviceID: UUID, platform: PushPlatform, token: String) async throws
    func unregister(deviceID: UUID, platform: PushPlatform) async throws
}

/// 同步触发：App 启动 / 前台切回 / 数据变更 30s 防抖 / 推送到达 / BGTaskScheduler（§9.1）。
protocol SyncTriggerService: Sendable {
    func syncNow() async
}
