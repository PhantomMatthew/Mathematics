import SwiftUI
import ExercitareClientCore

enum ExercitareMistakesTab: Hashable { case list, papers }
enum ExercitareLibraryTab: Hashable { case book, note, file, find }
enum ExercitareTutorMode: Hashable { case chat, assess }
enum ExercitareGroupsTab: Hashable { case classes, family, teach }
enum ExercitareGrade: String, CaseIterable, Hashable {
    case again, hard, good, easy
    var label: String {
        switch self {
        case .again: "忘记了"
        case .hard: "有点模糊"
        case .good: "想起来了"
        case .easy: "很熟练"
        }
    }
    var tone: ExercitareTone {
        switch self {
        case .again: .pink
        case .hard: .yellow
        case .good: .blue
        case .easy: .green
        }
    }
}

struct ExercitareUser {
    var name = "Matthew"
    var grade = "高二"
    var track = "理科"
    var phone = "13800000001"
    var book = "人教 A 版"
    var avatar = 0
    var image: ExercitareImage?
}

struct ExercitareReviewState {
    var queue: [String]
    var index = 0
    var shown = false
    var log: [(id: String, grade: ExercitareGrade)] = []
}

struct ExercitareMistakeFilter {
    var status: ExercitareStatus?
    var query = ""
    var tag: String?
    var book: String?
}

struct ExercitareTrashItem: Identifiable {
    let id = UUID()
    var mistake: ExercitareMistake?
    var note: ExercitareNote?
    var at: String
}

struct ExercitareFocus {
    var on = false
    var paused = false
    var total = 1500
    var left = 1500
    var start = Date()
}

struct ExercitarePracticeItem: Identifiable {
    let id = UUID()
    let question: ExercitareQuestion
    let order: [Int]
    var pick: Int?
    var submitted = false
    var added = false
}

struct ExercitarePractice {
    enum Mode { case setup, loading, running, done }
    var mode = Mode.setup
    var kp = "kp3"
    var count = 3
    var fromMistakes = false
    var items: [ExercitarePracticeItem] = []
    var index = 0
}

enum ExercitareFileRequest: String, Identifiable {
    case avatar, library, textbook, backup, capture, captureFolder
    var id: String { rawValue }
}

struct ExercitareCaptureForm {
    var stem = ""
    var mine = ""
    var answer = ""
    var solution = ""
    var kp = "kp3"
    var difficulty = 1
    var causes: [String] = []
    var tags: [String] = []
    var hints: [String] = []
    var source = "手动录入"
}

enum ExercitareMistakeMark: String, CaseIterable, Hashable, Identifiable {
    case circle, cross, redPen = "red_pen"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .circle: "画圈"
        case .cross: "打叉"
        case .redPen: "红笔批改"
        }
    }
    var symbol: String {
        switch self {
        case .circle: "circle"
        case .cross: "xmark"
        case .redPen: "pencil.and.scribble"
        }
    }
}

struct ExercitareBatchCaptureItem: Identifiable {
    enum Status { case waiting, recognizing, ready, excluded, failed, saving, saved }
    let id: UUID
    let groupID: UUID
    var name: String
    var url: URL
    var image: ExercitareImage?
    var remoteID: UUID?
    var content: MistakeContent?
    var kpIDs: [Int64] = []
    var marks: Set<ExercitareMistakeMark> = []
    var status: Status = .waiting
    var selected = false
    var failure: String?
    var questionNumber: Int?
    var splitCandidate = false

    init(id: UUID = UUID(), groupID: UUID? = nil, name: String, url: URL) {
        self.id = id
        self.groupID = groupID ?? id
        self.name = name
        self.url = url
    }
}

struct ExercitareCapture {
    enum Mode { case photo, page, folder, manual }
    var step = 1
    var mode: Mode = .photo
    var progress = 0.0
    var form = ExercitareCaptureForm()
    var regions = [true, true, true]
    var saved: [String] = []
    var markFilter: Set<ExercitareMistakeMark> = Set(ExercitareMistakeMark.allCases)
    var aiJudgeEnabled = false
    var hasBatchFilter: Bool { !markFilter.isEmpty || aiJudgeEnabled }
    var folderName: String?
    var batchItems: [ExercitareBatchCaptureItem] = []
    var batchRunning = false
    var batchPaused = false
    var batchImporting = false
    /// 连真实后端时：选中的照片、服务端上的错题 id、出错提示
    var image: ExercitareImage?
    var remoteID: String?
    var failure: String?
    var historyID: UUID?
}

struct ExercitareCaptureHistoryEntry: Identifiable {
    enum Status { case processing, awaitingImport, completed, partial, failed, cancelled }

    let id: UUID
    var mode: ExercitareCapture.Mode
    var title: String
    var createdAt: Date
    var status: Status
    var total: Int
    var savedIDs: [String] = []
    var failure: String?
    var items: [ExercitareBatchCaptureItem] = []
    var markFilter: Set<ExercitareMistakeMark> = Set(ExercitareMistakeMark.allCases)
    var aiJudgeEnabled = false
    var photoData: Data?
    var image: ExercitareImage?
    var form = ExercitareCaptureForm()
    var remoteID: String?

    init(id: UUID = UUID(), mode: ExercitareCapture.Mode, title: String, total: Int) {
        self.id = id
        self.mode = mode
        self.title = title
        self.createdAt = Date()
        self.status = .processing
        self.total = total
    }

    var failedCount: Int {
        if mode == .folder {
            return items.filter { $0.status == .failed || $0.failure != nil }.count
        }
        return status == .failed ? 1 : 0
    }

    var canRetry: Bool {
        if mode == .folder {
            return items.contains { item in
                switch item.status {
                case .waiting, .recognizing, .ready, .failed, .saving: return true
                case .excluded, .saved: return false
                }
            }
        }
        return status == .awaitingImport || status == .failed || status == .cancelled
    }
}

struct ExercitareChunk: Identifiable {
    let id = UUID()
    let kind: ExercitareSourceKind
    let refID: String
    let paragraph: Int?
    let symbol: String
    let name: String
    let text: String
}

struct ExercitareConfirm {
    var title: String
    var message: String
    var label: String
    var danger = true
    var action: @MainActor () -> Void
}

enum ExercitareModal: Identifiable {
    case palette, export, tags, books, trash, sources, addTask, aiPlan, newPaper, retestPaper, assign
    case editMistake(String)
    case redo(String)
    case preview(question: String, session: String)
    case assessmentPreview
    case confirm(ExercitareConfirm)
    case adjust(String)
    case restore(ExercitareBackup)

    var id: String {
        switch self {
        case .palette: "palette"
        case .export: "export"
        case .tags: "tags"
        case .books: "books"
        case .trash: "trash"
        case .sources: "sources"
        case .addTask: "addTask"
        case .aiPlan: "aiPlan"
        case .newPaper: "newPaper"
        case .retestPaper: "retestPaper"
        case .assign: "assign"
        case .editMistake(let id): "edit-\(id)"
        case .redo(let id): "redo-\(id)"
        case .preview(let q, let s): "preview-\(s)-\(q)"
        case .assessmentPreview: "assessment-preview"
        case .confirm(let c): "confirm-\(c.title)"
        case .adjust(let id): "adjust-\(id)"
        case .restore: "restore"
        }
    }
}

/// 整个演示 App 的状态与动作。数据按页面分在 ExercitareStore+*.swift 里。
@MainActor
final class ExercitareStore: ObservableObject {
    // 外壳
    @Published var loggedIn = true
    @Published var page: ExercitarePage = .home
    @Published var sidebarMini: Bool?
    @Published var modal: ExercitareModal?
    @Published var showNotices = false
    @Published var showCaptureSourcePicker = false
    @Published var fileRequest: ExercitareFileRequest?
    @Published var mistakeDetailPresented = false
    @Published var aiPanelPresented = false
    @Published var toastText: String?
    @Published var syncing = false
    @Published var syncAt = "今天 08:12"
    @Published var notices = ExercitareSeed.notices()
    @Published var focus = ExercitareFocus()
    @Published var focusLog = ExercitareSeed.focusLog()

    // 学习数据
    @Published var user = ExercitareUser()
    @Published var kps = ExercitareSeed.kps
    @Published var edges = ExercitareSeed.edges
    @Published var graphCanvas = CGSize(width: 800, height: 460)
    let bank = ExercitareSeed.bank
    let causes = ExercitareSeed.causes
    @Published var tags = ExercitareSeed.tags
    @Published var mistakes = ExercitareSeed.mistakes()
    @Published var trash: [ExercitareTrashItem] = []
    @Published var books = ExercitareSeed.books()
    @Published var papers = ExercitareSeed.papers()
    @Published var sections = ExercitareSeed.sections()
    @Published var notes = ExercitareSeed.notes()
    @Published var files = ExercitareSeed.files()
    @Published var sessions = ExercitareSeed.sessions()
    @Published var events = ExercitareSeed.events()
    @Published var practiceHistory = ExercitareSeed.practiceHistory()
    @Published var comps = ExercitareSeed.comps()
    @Published var classes = ExercitareSeed.classes()
    @Published var assignments = ExercitareSeed.assignments()
    @Published var family = ExercitareSeed.family()
    @Published var teaching = ExercitareSeed.teaching()
    let timeData = ExercitareSeed.time()

    // 模型设置
    @Published var providers = ExercitareSeed.providers()
    @Published var routes: [ExercitareTask: ExercitareRoute] = [
        .tutor: ExercitareRoute("ollama", "qwen2.5:14b"), .grade: ExercitareRoute("ollama", "qwen2.5:14b"),
        .gen: ExercitareRoute("ollama", "qwen2.5:14b"), .verify: ExercitareRoute("ollama", "qwen2.5:7b"), .tag: ExercitareRoute("ollama", "qwen2.5:7b")
    ]
    @Published var fallbackOn = true
    @Published var fallback = ExercitareRoute("ollama", "qwen2.5:7b")
    @Published var timeout = 25
    @Published var quota = 40
    @Published var alwaysPreview = false
    @Published var embed = ExercitareEmbedConfig()
    @Published var usage: [ExercitareUsage: Int] = Dictionary(uniqueKeysWithValues: ExercitareUsage.allCases.map { ($0, 0) })

    // 通知与账号设置
    @Published var notifyReview = true
    @Published var notifyAssign = true
    @Published var notifySystem = false
    @Published var quietHours = true
    @Published var quietStart = "22:30"
    @Published var quietEnd = "07:00"

    // 页面状态
    @Published var homeWeek = 0
    @Published var review = ExercitareReviewState(queue: [])
    @Published var filter = ExercitareMistakeFilter()
    @Published var mistakesTab = ExercitareMistakesTab.list
    @Published var selectedMistake: String? = "m1"
    @Published var shownAnswers: Set<String> = []
    @Published var hintCounts: [String: Int] = [:]
    @Published var diagShown: Set<String> = []
    @Published var selectedPaper = "pp1"
    @Published var aiPanelMistake = true
    @Published var aiPanelReader = true
    @Published var cap = ExercitareCapture()
    @Published var captureHistory: [ExercitareCaptureHistoryEntry] = []
    @Published var tutorSession = "t1"
    @Published var tutorMode = ExercitareTutorMode.chat
    @Published var tutorDrafts: [String: String] = [:]
    @Published var assess = ExercitareAssessState()
    @Published var practice = ExercitarePractice()
    @Published var selectedKP = "kp3"
    @Published var graphList = false
    @Published var graphFilter: ExercitareStatus?
    @Published var libTab = ExercitareLibraryTab.book
    @Published var libSection = "s32"
    @Published var libNote: String? = "n1"
    @Published var libQuery = ""
    @Published var libHit: Int?
    @Published var libFlash = 0
    @Published var marked: Set<String> = []
    @Published var speaking: String?
    @Published var planDay = 0
    @Published var compSelected = "c1"
    @Published var compHints: [String: Int] = [:]
    @Published var compSolution: Set<String> = []
    @Published var groupsTab = ExercitareGroupsTab.classes
    @Published var selectedAssignment = "a1"
    @Published var assignPicks: [String: Int] = [:]
    @Published var teachSelected = "ta1"
    @Published var teachStudent: Int?
    @Published var codesShown = false
    @Published var exportKind = ExercitareExportKind.mistakes
    @Published var exportScope = ExercitareExportScope.all
    @Published var exportKP = "kp3"
    @Published var exportAnswers = true
    @Published var exportBlank = true
    @Published var retestScope = ExercitareExportScope.unmastered
    @Published var retestKP = "kp3"
    @Published var retestShuffle = false
    @Published var retestCount = 10
    @Published var retestBusy = false
    @Published var retestJob: ExportJob?
    @Published var retestPreview: ExportJob?
    @Published var retestError: String?

    var seq = 100
    var syncTask: Task<Void, Never>?
    var toastTask: Task<Void, Never>?
    var focusTask: Task<Void, Never>?
    var captureTask: Task<Void, Never>?
    var embedTask: Task<Void, Never>?
    let speaker = ExercitareSpeaker()

    /// 连接真实后端时不为 nil（见 ExercitareLive.swift）；nil 就是纯演示数据，测试和预览用这个
    let env: AppEnvironment?
    let libraryStorageURL: URL?
    let libraryTextRecognizer: (any OnDeviceTextRecognizing)?
    let tutorModelDefaults: UserDefaults
    @Published var liveReady = false
    @Published var liveBusy = false
    @Published var liveError: String?
    @Published var photos: [String: ExercitareImage] = [:]
    var photoTasks: [String: Task<Void, Never>] = [:]
    var libraryImportTasks: [String: Task<Void, Never>] = [:]
    var planIDs: [String: UUID] = [:]
    var liveOriginals: [String: Mistake] = [:]
    var liveSnapshots: [String: String] = [:]
    var reviewSubmitted: Set<String> = []
    var liveTutorLoaded = false
    var liveSessionIDs: Set<String> = []
    @Published var tutorModelOptions: [ExercitareTutorModelOption] = []
    var tutorModelOptionsLoaded = false
    var tutorModelOptionsLoading = false
    @Published var tutorModelLoadFailed = false
    /// 退出登录时递增，让上一个账号未完成的在线请求作废
    var learningGeneration = 0
    var lastTutorRouteID = ""
    var tutorPreferenceScope: String?
    var tutorPreview: JSONValue?
    var tutorPreviewSessionID: String?
    var tutorPreviewQuestion = ""
    var tutorPreviewRouteID = ""
    var tutorPreviewReveal = false
    var assessmentPreview: JSONValue?
    var learningRequestIDs: [String: String] = [:]
    var learningRequestOverride: ((String, String, [String: JSONValue]?) async throws -> JSONValue)?

    init(env: AppEnvironment? = nil, libraryStorageURL: URL? = nil,
         libraryTextRecognizer: (any OnDeviceTextRecognizing)? = VisionTextRecognizer(),
         tutorModelDefaults: UserDefaults = .standard) {
        self.env = env
        self.libraryStorageURL = libraryStorageURL
        self.libraryTextRecognizer = libraryTextRecognizer
        self.tutorModelDefaults = tutorModelDefaults
        review = ExercitareReviewState(queue: mistakes.filter(\.due).map(\.id))
        if env != nil { clearDemoLearningData() }
        loadImportedLibrary()
    }

    // MARK: 查找

    func kp(_ id: String) -> ExercitareKP {
        kps.first { $0.id == id } ?? kps.first ?? ExercitareKP(id: ExercitareMap.noKP, name: "未归类", mastery: 0, x: 400, y: 230)
    }
    func mistake(_ id: String) -> ExercitareMistake? { mistakes.first { $0.id == id } }
    func section(_ id: String) -> ExercitareSection { sections.first { $0.id == id } ?? sections[0] }
    func note(_ id: String) -> ExercitareNote? { notes.first { $0.id == id } }
    func question(_ id: String) -> ExercitareQuestion { bank.first { $0.id == id } ?? bank[0] }
    func newID(_ prefix: String) -> String { seq += 1; return "\(prefix)\(seq)" }

    /// 这个知识点及其所有下级知识点上的错题（图谱里点上级节点时要看到整条分支）
    func mistakes(inKP id: String) -> [ExercitareMistake] {
        var ids: Set<String> = [id]
        var grew = true
        while grew {
            grew = false
            for e in edges where isTree && ids.contains(e.0) && !ids.contains(e.1) {
                ids.insert(e.1); grew = true
            }
        }
        return mistakes.filter { ids.contains($0.kp) }
    }

    /// 真实后端的连线是上下级关系；演示数据的连线是先修关系，只算本节点自己的错题
    var isTree: Bool { isLive }

    var dueCount: Int { mistakes.filter(\.due).count }
    func count(_ s: ExercitareStatus) -> Int { mistakes.filter { $0.status == s }.count }
    var weakKPs: [ExercitareKP] { kps.sorted { $0.mastery < $1.mastery } }
    func events(on day: Int) -> [ExercitareEvent] { events.filter { $0.day == day }.sorted { $0.start < $1.start } }
    var unreadCount: Int { notices.filter(\.unread).count }
    var usedAI: Int { usage.values.reduce(0, +) }

    func inBook(_ m: ExercitareMistake, _ b: ExercitareBook) -> Bool {
        b.smart ? (b.ruleStatus == nil || m.status == b.ruleStatus) && (b.ruleKP == nil || m.kp == b.ruleKP) : b.ids.contains(m.id)
    }

    // MARK: 外壳

    func go(_ p: ExercitarePage) {
        if p != .library { stopSpeaking() }
        page = p
        showNotices = false
        if p == .tutor, isLive {
            Task { await liveLoadTutorSessions() }
        }
    }

    func toast(_ text: String) {
        toastText = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            if !Task.isCancelled { toastText = nil }
        }
    }

    /// 本机修改后触发一次演示用的同步
    func touch() {
        syncing = true
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            if !Task.isCancelled {
                syncing = false
                syncAt = "今天 \(ExercitareDate.hm(Date()))"
            }
        }
    }

    /// 「立即同步」：连后端时真的同步一轮，演示模式只播放动画
    func syncNow() {
        if isLive { liveSync() } else { touch() }
    }

    func confirm(_ title: String, _ message: String, label: String = "确认", danger: Bool = true, _ action: @escaping @MainActor () -> Void) {
        modal = .confirm(ExercitareConfirm(title: title, message: message, label: label, danger: danger, action: action))
    }

    func closeModal() { modal = nil }

    func logout() {
        confirm("退出登录", "退出后需要重新登录才能继续学习。本机未同步的修改会保留。", label: "退出登录", danger: false) { [self] in
            stopSpeaking()
            if isLive { liveLogout() } else { loggedIn = false }
        }
    }

    func login(message: String? = nil) {
        loggedIn = true
        go(.home)
        toast(message ?? "欢迎回来，\(user.name)")
    }

    func markAllNoticesRead() { for i in notices.indices { notices[i].unread = false } }
    func openNotice(_ n: ExercitareNotice) {
        if let i = notices.firstIndex(where: { $0.id == n.id }) { notices[i].unread = false }
        go(n.page)
    }

    // MARK: 跳转

    func openMistake(_ id: String) {
        filter = ExercitareMistakeFilter()
        mistakesTab = .list
        selectedMistake = id
        mistakeDetailPresented = true
        go(.mistakes)
    }
    func openKP(_ id: String) { selectedKP = id; graphList = false; graphFilter = nil; go(.graph) }
    func openNote(_ id: String) { libTab = .note; libNote = id; go(.library) }
    func openSection(_ id: String, flash: Bool = false, hit: Int? = nil) {
        libTab = .book
        libSection = id
        libHit = hit
        if flash { libFlash += 1 }
        go(.library)
    }
    func open(_ link: ExercitareLink) {
        switch link.kind {
        case .section: openSection(link.id, flash: true)
        case .mistake: openMistake(link.id)
        case .note: openNote(link.id)
        case .file: libTab = .file; go(.library)
        }
    }
}

enum ExercitareExportKind: Hashable { case mistakes, report }
enum ExercitareExportScope: Hashable { case all, unmastered, due, kp }
