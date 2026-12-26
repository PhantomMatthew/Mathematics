import Foundation
import ExercitareClientCore

/// 生产环境接线（AppEnvironment.live）：
///   APIClient（APISIX 网关）+ GRDBLocalStore（SQLite SSOT）+ AuthSession（Keychain token）
///   + SyncEngine + SyncScheduler（启动/前台/30s 防抖/后台任务）
///
/// 数据流（ARCHITECTURE.md §4.1，UI → Domain → Data 单向）：
/// - 登录：LiveAuthService → /auth/* → AuthSession.didLogin 写 Keychain
/// - 登出：设置页手动登出 / AuthSession refresh 被拒（会话失效）→ SignOutCoordinator
///   统一清理（/auth/logout 吊销 + 清 Keychain + resetAll 清库归零）→ isLoggedIn=false 回登录页
/// - 浏览/复习：LocalMistake/ReviewService 直读本地库（离线可用，§9.3）；
///   评分经 GRDBLocalStore.recordLocalReview 本地即时计算 + review_log 入 PENDING 队列
/// - 错题编辑：LocalMistakeService.update 本地回写 PENDING + update mutation 入队（离线优先）
/// - 自由标签：LocalTagService 读本地 tags 表；增/改/删落库 PENDING + tag mutation 入队
/// - 导出：LiveExportService 走 /exports REST；download_url 预签名免鉴权由视图层直接打开
/// - 知识图谱：LocalKnowledgeService 读 catalog 三表（仅下行，§7）+ 本地染色统计
/// - 死信：LocalDeadLetterService 读 mutations 表 DEAD 条目，支持重试/丢弃（§9.2）
/// - 同步：SyncScheduler 驱动 SyncEngine.syncAll 后台对账

// MARK: - 生产服务实现

final class LiveAuthService: AuthService, @unchecked Sendable {
    private let client: APIClient
    private let session: AuthSession
    private let afterLogin: (@Sendable () async -> Void)?

    init(client: APIClient, session: AuthSession, afterLogin: (@Sendable () async -> Void)? = nil) {
        self.client = client
        self.session = session
        self.afterLogin = afterLogin
    }

    func sendCode(phone: String) async throws {
        try await client.sendSMSCode(phone: phone)
    }
    func previewLearnerHandoff(code: String) async throws -> JSONValue {
        try await client.previewLearnerHandoff(code: code)
    }
    func learnerLogin(credentials: JSONValue) async throws {
        let pair = try await client.learnerLogin(credentials: credentials)
        try await session.didLogin(pair: pair)
        await afterLogin?()
    }

    func login(phone: String, code: String, confirmRestore: Bool) async throws {
        let pair = try await client.login(phone: phone, code: code, confirmRestore: confirmRestore)
        try await session.didLogin(pair: pair)
        await afterLogin?()
    }
}

/// 错题浏览/编辑：直读本地库（SSOT，§9.3 断网可用）。
/// 编辑为离线优先（openapi 无 PATCH /mistakes）：本地回写 + update mutation 入队，
/// 上行由 SyncScheduler 30s 防抖驱动；冲突按 §6.3 快照 + 服务端覆盖收敛。
final class LocalMistakeService: MistakeService, @unchecked Sendable {
    private let store: GRDBLocalStore
    private let scheduler: SyncScheduler

    init(store: GRDBLocalStore, scheduler: SyncScheduler) {
        self.store = store
        self.scheduler = scheduler
    }

    func list(tagID: UUID?) async throws -> [Mistake] {
        try await store.fetchMistakes(tagID: tagID)
    }

    func detail(id: UUID) async throws -> Mistake? {
        try await store.fetchMistake(id: id)
    }

    func update(_ mistake: Mistake) async throws -> Mistake {
        let updated = try await store.updateLocalMistake(mistake)
        // 数据变更 → 30s 防抖触发同步（§9.1）
        await scheduler.notifyChanged()
        return updated
    }

    func create(subjectID: Int, content: MistakeContent, difficulty: Int, kpIDs: [Int64], tagIDs: [UUID]) async throws -> Mistake {
        try await store.validateCatalogSelection(subjectID: subjectID, kpIDs: kpIDs)
        let mistake = try await store.createLocalMistake(
            subjectID: subjectID, imageObjectKeys: [], content: content,
            source: "manual", difficulty: difficulty, kpIDs: kpIDs, tagIDs: tagIDs
        )
        await scheduler.notifyChanged()
        return mistake
    }

    func delete(id: UUID) async throws {
        try await store.deleteLocalMistake(id: id)
        await scheduler.notifyChanged()
    }

    func snapshots(mistakeID: UUID) async throws -> [LocalSnapshot] {
        try await store.fetchMistakeSnapshots(mistakeID: mistakeID)
    }

    func batch(ids: [UUID], action: MistakeBatchAction) async throws -> MistakeBatchResult {
        let result = try await store.applyLocalBatch(ids: ids, action: action)
        await scheduler.notifyChanged()
        return result
    }
}

/// 自由标签：本地库 SSOT（离线优先）——读全量列表；增/改/删本地落库 PENDING +
/// mutation 入队（entity_type="tag"，payload 对齐服务端 tagPayload），上行由
/// SyncScheduler 30s 防抖驱动（§9.1）。系统预置标签只读（store 层兜底拒绝）。
final class LocalTagService: TagService, @unchecked Sendable {
    private let store: GRDBLocalStore
    private let scheduler: SyncScheduler

    init(store: GRDBLocalStore, scheduler: SyncScheduler) {
        self.store = store
        self.scheduler = scheduler
    }

    func list() async throws -> [Tag] {
        try await store.fetchTags()
    }

    func create(name: String) async throws -> Tag {
        let tag = try await store.createLocalTag(name: name)
        // 数据变更 → 30s 防抖触发同步（§9.1）
        await scheduler.notifyChanged()
        return tag
    }

    func rename(id: UUID, name: String) async throws {
        try await store.renameLocalTag(id: id, name: name)
        await scheduler.notifyChanged()
    }

    func delete(id: UUID) async throws {
        try await store.deleteLocalTag(id: id)
        await scheduler.notifyChanged()
    }
}

/// 知识树：catalog 域 sync 下行后直读本地库（断网可用 §9.3）；详情/脉络/诊断走在线权威接口。
final class LocalKnowledgeService: KnowledgeService, @unchecked Sendable {
    private let store: GRDBLocalStore
    private let client: APIClient
    private let lock = NSLock()
    /// nil＝尚未取得；[:]＝无选择/取不到（显示全部，不写死任何学科/教材）
    private var selections: [Int: Int]?

    init(store: GRDBLocalStore, client: APIClient) {
        self.store = store
        self.client = client
    }

    private func cachedSelections() -> [Int: Int]? {
        lock.lock(); defer { lock.unlock() }
        return selections
    }

    private func setSelections(_ value: [Int: Int]?) {
        lock.lock(); selections = value; lock.unlock()
    }

    func forest() async throws -> [SubjectTree] {
        let tree = try await store.fetchKnowledgeTree()
        var current = cachedSelections()
        if current == nil {
            // 尽力而为：离线/失败时回退显示全部，下次再试
            if let overview = try? await client.getCurricula() {
                current = overview.selectionBySubject
                setSelections(current)
            }
        }
        return CurriculumFilter.filter(tree, selections: current ?? [:])
    }

    func curricula() async throws -> CurriculaOverview {
        let overview = try await client.getCurricula()
        setSelections(overview.selectionBySubject)
        return overview
    }

    func selectCurriculum(subjectID: Int, curriculumID: Int) async throws {
        _ = try await client.setCurriculumSelection(subjectID: subjectID, curriculumID: curriculumID)
        setSelections(nil)
    }

    func mappings(id: Int64) async throws -> KnowledgePointMappings {
        do {
            return try await client.getKnowledgeMappings(id: id).sorted()
        } catch {
            return try await store.fetchKnowledgeMappings(kpID: id)
        }
    }

    func resetSession() { setSelections(nil) }

    func overlayStats() async throws -> [Int64: KnowledgeOverlayStat] {
        try await store.fetchKnowledgeOverlayStats()
    }

    func knowledgeEdges() async throws -> [KnowledgeEdge] {
        try await store.fetchKnowledgeEdges()
    }

    func knowledgePoint(id: Int64) async throws -> KnowledgePointDetail {
        try await client.getKnowledgePoint(id: id)
    }

    func knowledgeLineage(id: Int64) async throws -> KnowledgeLineage {
        try await client.getKnowledgeLineage(id: id)
    }

    func knowledgeDiagnosis(id: Int64) async throws -> KnowledgeDiagnosis {
        try await client.getKnowledgeDiagnosis(id: id)
    }
}

/// 死信：本地 mutations 表 DEAD 条目（§9.2）；重试后触发 30s 防抖同步（§9.1）
final class LocalDeadLetterService: DeadLetterService, @unchecked Sendable {
    private let store: GRDBLocalStore
    private let scheduler: SyncScheduler

    init(store: GRDBLocalStore, scheduler: SyncScheduler) {
        self.store = store
        self.scheduler = scheduler
    }

    func list() async throws -> [DeadMutation] {
        try await store.fetchDeadMutations()
    }

    func retry(_ mutationID: UUID) async throws {
        try await store.retryDeadMutation(mutationID: mutationID)
        // 回 PENDING 队列 → 触发防抖推送
        await scheduler.notifyChanged()
    }

    func discard(_ mutationID: UUID) async throws {
        try await store.discardDeadMutation(mutationID: mutationID)
    }
}

/// 复习：队列本地生成；评分本地即时计算 + 入上行队列，随后 sync 对账
final class LocalReviewService: ReviewService, @unchecked Sendable {
    private let store: GRDBLocalStore
    private let scheduler: SyncScheduler

    init(store: GRDBLocalStore, scheduler: SyncScheduler) {
        self.store = store
        self.scheduler = scheduler
    }

    func todayQueue() async throws -> [TodayReviewItem] {
        try await store.fetchDueReviewItems()
    }

    func submit(planID: UUID, mistakeID: UUID, grade: Grade) async throws -> ReviewEngine.State {
        let state = try await store.recordLocalReview(planID: planID, mistakeID: mistakeID, grade: grade)
        // 数据变更 → 30s 防抖触发同步（§9.1）
        await scheduler.notifyChanged()
        return state
    }
}

/// 同步触发协议的生产实现：委托给 SyncScheduler
final class SchedulerSyncTrigger: SyncTriggerService, @unchecked Sendable {
    private let scheduler: SyncScheduler

    init(scheduler: SyncScheduler) {
        self.scheduler = scheduler
    }

    func syncNow() async {
        await scheduler.syncNow()
    }
}

final class LiveProfileService: ProfileService, @unchecked Sendable {
    private let client: APIClient

    init(client: APIClient) {
        self.client = client
    }

    func load() async throws -> User {
        try await client.me()
    }

    func update(nickname: String, grade: Int) async throws -> User {
        try await client.updateProfile(
            nickname: ProfileValidation.validatedNickname(nickname),
            grade: ProfileValidation.validatedGrade(grade)
        )
    }
}

final class LivePushTokenService: PushTokenService, @unchecked Sendable {
    private let client: APIClient

    init(client: APIClient) {
        self.client = client
    }

    func register(deviceID: UUID, platform: PushPlatform, token: String) async throws {
        try await client.registerPushToken(deviceID: deviceID, platform: platform, token: token)
    }

    func unregister(deviceID: UUID, platform: PushPlatform) async throws {
        try await client.unregisterPushToken(deviceID: deviceID, platform: platform)
    }
}

/// 录入：STS 直传（/uploads/sts → PUT）→ 本地落库 PENDING 入队（离线优先，§4.1）
/// → confirm-ocr 在线确认后本地回写标 SYNCED（不入上行队列，confirm 非本地编辑）
final class LiveCaptureService: CaptureService, SheetCaptureService, @unchecked Sendable {
    private let client: APIClient
    private let store: GRDBLocalStore
    private let scheduler: SyncScheduler

    init(client: APIClient, store: GRDBLocalStore, scheduler: SyncScheduler) {
        self.client = client
        self.store = store
        self.scheduler = scheduler
    }

    func uploadImage(data: Data, fileExt: String, contentType: String) async throws -> String {
        let sts = try await client.requestSTS(purpose: "mistake_image", fileExt: fileExt)
        guard let url = URL(string: sts.credential.url) else {
            throw APIClient.APIError.decoding("STS 凭证 url 非法: \(sts.credential.url)")
        }
        try await client.uploadToSTS(url: url, data: data, contentType: contentType)
        return sts.objectKey
    }

    func createLocalMistake(subjectID: Int, difficulty: Int, objectKey: String) async throws -> Mistake {
        try await store.validateCatalogSelection(subjectID: subjectID)
        let mistake = try await store.createLocalMistake(
            subjectID: subjectID, imageObjectKeys: [objectKey], difficulty: difficulty
        )
        // 数据变更 → 30s 防抖触发同步（§9.1）
        await scheduler.notifyChanged()
        return mistake
    }

    func createSheetMistake(id: UUID, subjectID: Int, crop: Data, original: Data,
                            originalExtension: String, originalContentType: String) async throws -> Mistake {
        try await store.validateCatalogSelection(subjectID: subjectID)
        if let existing = try await store.fetchMistake(id: id) { return existing }
        let originalKey = try await uploadImage(data: original, fileExt: originalExtension, contentType: originalContentType)
        let cropKey = try await uploadImage(data: crop, fileExt: "jpg", contentType: "image/jpeg")
        let mistake = try await store.createLocalMistake(id: id, subjectID: subjectID,
            imageObjectKeys: [cropKey, originalKey], difficulty: 3)
        await scheduler.notifyChanged()
        return mistake
    }

    func mistake(id: UUID) async throws -> Mistake? {
        try await store.fetchMistake(id: id)
    }

    func confirmOCR(id: UUID, content: MistakeContent, kpIDs: [Int64], accepted: Bool) async throws -> Mistake {
        let confirmed = try await client.confirmOCR(id: id, content: content, kpIDs: kpIDs, accepted: accepted)
        // 在线动作：服务端已改，本地即时回写标 SYNCED（可等下行，即时回写体验好；
        // 若 create 仍在 PENDING，其队列 payload 独立上行，分歧由后续下行按 §6 收敛）
        if confirmed.id != id {
            try await store.applyDuplicateOcrConfirmation(confirmed, candidateID: id)
        } else {
            try await store.applyConfirmedMistake(confirmed)
        }
        return confirmed
    }
}

/// 练习：纯在线 REST 转发（/practice/*）；转错题成功后立即触发一轮同步，新错题尽快下行入本地库
final class LivePracticeService: PracticeService, @unchecked Sendable {
    private let client: APIClient
    private let scheduler: SyncScheduler

    init(client: APIClient, scheduler: SyncScheduler) {
        self.client = client
        self.scheduler = scheduler
    }

    func createSet(source: PracticeSet.Source, mistakeIDs: [UUID]?, kpID: Int64?, perMistake: Int?, timeLimitS: Int?) async throws -> CreatePracticeSetResult {
        try await client.createPracticeSet(source: source, mistakeIDs: mistakeIDs, kpID: kpID,
                                           perMistake: perMistake, timeLimitS: timeLimitS)
    }

    func listSets(cursor: String?) async throws -> PracticeSetPage {
        try await client.listPracticeSets(cursor: cursor)
    }

    func set(id: UUID) async throws -> PracticeSetDetail {
        try await client.getPracticeSet(id: id)
    }

    func submitAnswers(setID: UUID, answers: [PracticeAnswerSheet.Answer]) async throws -> PracticeSubmitResult {
        try await client.submitPracticeAnswers(setID: setID, answers: answers)
    }

    func result(setID: UUID) async throws -> PracticeResult {
        try await client.getPracticeResult(setID: setID)
    }

    func reportProblem(problemID: UUID, reason: String, categories: [PracticeProblemReport.Category]) async throws {
        try await client.reportPracticeProblem(problemID: problemID, reason: reason, categories: categories)
    }

    func itemToMistake(itemID: UUID) async throws -> Mistake {
        let mistake = try await client.practiceItemToMistake(itemID: itemID)
        // 新错题经 sync 下行入本地库（§7）：立即触发一轮，避免等 30s 防抖
        await scheduler.syncNow()
        return mistake
    }
}

final class LiveStatsService: StatsService {
    private let client: APIClient

    init(client: APIClient) {
        self.client = client
    }

    func snapshot(subjectID: Int?, range: StatsRange) async throws -> StatsSnapshot {
        let subjectID = subjectID ?? 0
        async let overview = client.getStatsOverview()
        async let weakness = client.getStatsWeakness(subjectID: subjectID)
        async let trend = client.getStatsTrend(range: range, subjectID: subjectID)
        return try await StatsSnapshot(overview: overview, weakness: weakness, trend: trend)
    }
}

/// 导出：纯在线 REST 转发（/exports）；download_url 的打开由视图层直接进行
/// （预签名 URL 免 Bearer，不经 APIClient，避免双鉴权被 S3 拒）
final class LiveExportService: ExportService, @unchecked Sendable {
    private let client: APIClient

    init(client: APIClient) {
        self.client = client
    }

    func create(type: ExportType, filters: ExportFilters?, includeAnswers: Bool, shuffle: Bool, questionLimit: Int?) async throws -> CreateExportResult {
        // 全空筛选等价于不带 filters，请求体保持最小（与 openapi filters 全可选一致）
        let effective = filters.flatMap { $0.isEmpty ? nil : $0 }
        return try await client.createExport(
            type: type, filters: effective,
            options: ExportOptions(includeAnswers: includeAnswers, shuffle: shuffle, questionLimit: questionLimit)
        )
    }

    func list(cursor: String?) async throws -> ExportJobPage {
        try await client.listExports(cursor: cursor)
    }

    func job(id: UUID) async throws -> ExportJob {
        try await client.getExport(id: id)
    }
}

// MARK: - 设备 ID（X-Device-Id，§11：冲突诊断/设备数限制）
enum DeviceID {
    private static let key = "com.exercitare.device-id"

    /// 首次启动生成并持久化（UserDefaults）
    static var current: UUID {
        if let text = UserDefaults.standard.string(forKey: key),
           let id = UUID(uuidString: text) {
            return id
        }
        if let text = UserDefaults.standard.string(forKey: LegacyAppIdentity.deviceIDKey),
           let id = UUID(uuidString: text) {
            UserDefaults.standard.set(id.uuidString, forKey: key)
            return id
        }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }
}

// MARK: - 生产环境工厂

extension AppEnvironment {
    /// 网关地址：Info.plist `ExercitareAPIBaseURL` 优先（xcconfig 按环境注入，
    /// 真机调试填局域网 IP）；缺省 http://localhost:9080 是**开发缺省值**——
    /// 本机 APISIX 网关，仅 iOS 模拟器/本机 macOS 可达，真机与生产必须显式配置。
    static func defaultBaseURL(bundle: Bundle = .main) -> URL {
        if let value = bundle.object(forInfoDictionaryKey: "ExercitareAPIBaseURL") as? String,
           let url = URL(string: value), url.scheme != nil {
            return url
        }
        // 开发缺省：本机 APISIX 网关（见 deploy/compose；真机请配 ExercitareAPIBaseURL）
        return URL(string: "http://localhost:9080")!
    }

    /// 生产环境：Keychain token + GRDB 本地库 + 网关 APIClient。
    ///
    /// 启动流程：access 有效直接进首页；refresh 有效则先静默恢复，其余情况回登录页。
    /// 恢复期间不启动同步，避免与 401 刷新竞争。
    static func live(
        baseURL: URL = defaultBaseURL(),
        tokenStore: TokenStore = KeychainTokenStore(legacyServices: LegacyAppIdentity.keychainServices),
        localStore: GRDBLocalStore? = nil
    ) -> AppEnvironment {

        // APIClient 与 AuthSession 互相依赖（client 需要 token 回调，session 需要 client.refresh），
        // 用 box 先建 client 再回填 session。
        final class SessionBox: @unchecked Sendable { var session: AuthSession? }
        let box = SessionBox()
        let client = APIClient(
            configuration: .init(baseURL: baseURL, deviceID: DeviceID.current),
            tokenProvider: { await box.session?.accessToken() },
            tokenRefresher: { try await box.session?.refreshAfterUnauthorized() ?? nil },
            notebookIdentityProvider: { try? tokenStore.load()?.accessToken }
        )
        // 会话失效 → 统一登出清理路径（协调器在下方创建，box 回填）
        final class SignOutBox: @unchecked Sendable { var coordinator: SignOutCoordinator? }
        let signOutBox = SignOutBox()
        let session = AuthSession(
            store: tokenStore,
            refresher: { refreshToken in try await client.refresh(refreshToken: refreshToken) },
            onSessionInvalidated: {
                _ = Task { await signOutBox.coordinator?.sessionInvalidated() }
            }
        )
        box.session = session

        // 本地库打不开按 §8.3 删库重建（游标随新库归零触发全量重拉），
        // 重建仍失败才是不可恢复启动故障
        let store = localStore ?? (try! GRDBLocalStore.makeDefaultWithRecovery())
        let engine = SyncEngine(store: store, api: client)
        final class EnvironmentBox: @unchecked Sendable { var env: AppEnvironment? }
        let envBox = EnvironmentBox()
        let scheduler = SyncScheduler(sync: {
            do {
                try await engine.syncAll()
                Task { @MainActor in envBox.env?.setSyncError(nil) }
            } catch {
                // 本地修改与队列保持原状；后续触发可重试，失败同时发布到主界面。
                let message = error.localizedDescription
                Task { @MainActor in envBox.env?.setSyncError(message) }
            }
        })

        // 登出清理：手动登出先吊销服务端 refresh_token，随后清 Keychain + 清本地库 +
        // 游标归零，最后回调翻转登录态（env 在下方创建，box 回填）
        let signOut = SignOutCoordinator(
            session: session,
            store: store,
            serverLogout: { try await client.logout() },
            serverDeleteAccount: { try await client.deleteAccount() },
            pushTokenCleanup: {
                try? await client.unregisterPushToken(deviceID: DeviceID.current, platform: .ios)
            },
            beforeCleanup: { await scheduler.stopAndWait() },
            onSignedOut: { await envBox.env?.didSignOut() }
        )
        signOutBox.coordinator = signOut

        let storedTokens = try? tokenStore.load()
        let loggedIn = storedTokens?.isAccessValid(now: Date()) ?? false
        let needsRestore = !loggedIn && (storedTokens?.isRefreshValid(now: Date()) ?? false)
        let sessionRestorer: (@Sendable () async -> Bool)?
        if needsRestore {
            sessionRestorer = {
                let restored = await session.restoreSession()
                if restored { await scheduler.start() }
                return restored
            }
        } else {
            sessionRestorer = nil
        }

        let env = AppEnvironment(
            auth: LiveAuthService(
                client: client, session: session,
                afterLogin: { await scheduler.start() }
            ),
            review: LocalReviewService(store: store, scheduler: scheduler),
            mistakes: LocalMistakeService(store: store, scheduler: scheduler),
            tags: LocalTagService(store: store, scheduler: scheduler),
            knowledge: LocalKnowledgeService(store: store, client: client),
            deadLetters: LocalDeadLetterService(store: store, scheduler: scheduler),
            capture: LiveCaptureService(client: client, store: store, scheduler: scheduler),
            practice: LivePracticeService(client: client, scheduler: scheduler),
            stats: LiveStatsService(client: client),
            export: LiveExportService(client: client),
            pushTokens: LivePushTokenService(client: client),
            profile: LiveProfileService(client: client),
            sync: SchedulerSyncTrigger(scheduler: scheduler),
            onDeviceOCR: VisionTextRecognizer(),
            org: client,
            isLoggedIn: loggedIn,
            syncScheduler: scheduler,
            signOut: signOut,
            sessionRestorer: sessionRestorer
        )
        env.notebook = client
        envBox.env = env

        if !needsRestore {
            Task { await scheduler.start() }
        }
        return env
    }
}

extension APIClient: OrgService {}
