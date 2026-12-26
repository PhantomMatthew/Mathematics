import SwiftUI
import ExercitareClientCore

enum ZYMistakesTab: Hashable { case list, papers }
enum ZYLibraryTab: Hashable { case book, note, file, find }
enum ZYTutorMode: Hashable { case chat, assess }
enum ZYGroupsTab: Hashable { case classes, family, teach }
enum ZYGrade: String, CaseIterable, Hashable {
    case again, hard, good, easy
    var label: String {
        switch self {
        case .again: "忘记了"
        case .hard: "有点模糊"
        case .good: "想起来了"
        case .easy: "很熟练"
        }
    }
    var tone: ZYTone {
        switch self {
        case .again: .pink
        case .hard: .yellow
        case .good: .blue
        case .easy: .green
        }
    }
}

struct ZYUser {
    var name = "Matthew"
    var grade = "高二"
    var track = "理科"
    var phone = "13800000001"
    var book = "人教 A 版"
    var avatar = 0
    var image: ZYImage?
}

struct ZYReviewState {
    var queue: [String]
    var index = 0
    var shown = false
    var log: [(id: String, grade: ZYGrade)] = []
}

struct ZYMistakeFilter {
    var status: ZYStatus?
    var query = ""
    var tag: String?
    var book: String?
}

struct ZYTrashItem: Identifiable {
    let id = UUID()
    var mistake: ZYMistake?
    var note: ZYNote?
    var at: String
}

struct ZYFocus {
    var on = false
    var paused = false
    var total = 1500
    var left = 1500
    var start = Date()
}

struct ZYPracticeItem: Identifiable {
    let id = UUID()
    let question: ZYQuestion
    let order: [Int]
    var pick: Int?
    var submitted = false
    var added = false
}

struct ZYPractice {
    enum Mode { case setup, loading, running, done }
    var mode = Mode.setup
    var kp = "kp3"
    var count = 3
    var fromMistakes = false
    var items: [ZYPracticeItem] = []
    var index = 0
}

enum ZYFileRequest: String, Identifiable {
    case avatar, library, textbook, backup, capture, captureFolder
    var id: String { rawValue }
}

struct ZYCaptureForm {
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

enum ZYMistakeMark: String, CaseIterable, Hashable, Identifiable {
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

struct ZYBatchCaptureItem: Identifiable {
    enum Status { case waiting, recognizing, ready, excluded, failed, saving, saved }
    let id: UUID
    let groupID: UUID
    var name: String
    var url: URL
    var image: ZYImage?
    var remoteID: UUID?
    var content: MistakeContent?
    var kpIDs: [Int64] = []
    var marks: Set<ZYMistakeMark> = []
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

struct ZYCapture {
    enum Mode { case photo, page, folder, manual }
    var step = 1
    var mode: Mode = .photo
    var progress = 0.0
    var form = ZYCaptureForm()
    var regions = [true, true, true]
    var saved: [String] = []
    var markFilter: Set<ZYMistakeMark> = Set(ZYMistakeMark.allCases)
    var aiJudgeEnabled = false
    var hasBatchFilter: Bool { !markFilter.isEmpty || aiJudgeEnabled }
    var folderName: String?
    var batchItems: [ZYBatchCaptureItem] = []
    var batchRunning = false
    var batchPaused = false
    var batchImporting = false
    /// 连真实后端时：选中的照片、服务端上的错题 id、出错提示
    var image: ZYImage?
    var remoteID: String?
    var failure: String?
    var historyID: UUID?
}

struct ZYCaptureHistoryEntry: Identifiable {
    enum Status { case processing, awaitingImport, completed, partial, failed, cancelled }

    let id: UUID
    var mode: ZYCapture.Mode
    var title: String
    var createdAt: Date
    var status: Status
    var total: Int
    var savedIDs: [String] = []
    var failure: String?
    var items: [ZYBatchCaptureItem] = []
    var markFilter: Set<ZYMistakeMark> = Set(ZYMistakeMark.allCases)
    var aiJudgeEnabled = false
    var photoData: Data?
    var image: ZYImage?
    var form = ZYCaptureForm()
    var remoteID: String?

    init(id: UUID = UUID(), mode: ZYCapture.Mode, title: String, total: Int) {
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

struct ZYChunk: Identifiable {
    let id = UUID()
    let kind: ZYSourceKind
    let refID: String
    let paragraph: Int?
    let symbol: String
    let name: String
    let text: String
}

struct ZYConfirm {
    var title: String
    var message: String
    var label: String
    var danger = true
    var action: @MainActor () -> Void
}

enum ZYModal: Identifiable {
    case palette, export, tags, books, trash, sources, addTask, aiPlan, newPaper, retestPaper, assign
    case editMistake(String)
    case redo(String)
    case preview(question: String, session: String)
    case assessmentPreview
    case confirm(ZYConfirm)
    case adjust(String)
    case restore(ZYBackup)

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

/// 整个演示 App 的状态与动作。数据按页面分在 ZYStore+*.swift 里。
@MainActor
final class ZYStore: ObservableObject {
    // 外壳
    @Published var loggedIn = true
    @Published var page: ZYPage = .home
    @Published var sidebarMini: Bool?
    @Published var modal: ZYModal?
    @Published var showNotices = false
    @Published var showCaptureSourcePicker = false
    @Published var fileRequest: ZYFileRequest?
    @Published var mistakeDetailPresented = false
    @Published var aiPanelPresented = false
    @Published var toastText: String?
    @Published var syncing = false
    @Published var syncAt = "今天 08:12"
    @Published var notices = ZYSeed.notices()
    @Published var focus = ZYFocus()
    @Published var focusLog = ZYSeed.focusLog()

    // 学习数据
    @Published var user = ZYUser()
    @Published var kps = ZYSeed.kps
    @Published var edges = ZYSeed.edges
    @Published var graphCanvas = CGSize(width: 800, height: 460)
    let bank = ZYSeed.bank
    let causes = ZYSeed.causes
    @Published var tags = ZYSeed.tags
    @Published var mistakes = ZYSeed.mistakes()
    @Published var trash: [ZYTrashItem] = []
    @Published var books = ZYSeed.books()
    @Published var papers = ZYSeed.papers()
    @Published var sections = ZYSeed.sections()
    @Published var notes = ZYSeed.notes()
    @Published var files = ZYSeed.files()
    @Published var sessions = ZYSeed.sessions()
    @Published var events = ZYSeed.events()
    @Published var practiceHistory = ZYSeed.practiceHistory()
    @Published var comps = ZYSeed.comps()
    @Published var classes = ZYSeed.classes()
    @Published var assignments = ZYSeed.assignments()
    @Published var family = ZYSeed.family()
    @Published var teaching = ZYSeed.teaching()
    let timeData = ZYSeed.time()

    // 模型设置
    @Published var providers = ZYSeed.providers()
    @Published var routes: [ZYTask: ZYRoute] = [
        .tutor: ZYRoute("ollama", "qwen2.5:14b"), .grade: ZYRoute("ollama", "qwen2.5:14b"),
        .gen: ZYRoute("ollama", "qwen2.5:14b"), .verify: ZYRoute("ollama", "qwen2.5:7b"), .tag: ZYRoute("ollama", "qwen2.5:7b")
    ]
    @Published var fallbackOn = true
    @Published var fallback = ZYRoute("ollama", "qwen2.5:7b")
    @Published var timeout = 25
    @Published var quota = 40
    @Published var alwaysPreview = false
    @Published var embed = ZYEmbedConfig()
    @Published var usage: [ZYUsage: Int] = Dictionary(uniqueKeysWithValues: ZYUsage.allCases.map { ($0, 0) })

    // 通知与账号设置
    @Published var notifyReview = true
    @Published var notifyAssign = true
    @Published var notifySystem = false
    @Published var quietHours = true
    @Published var quietStart = "22:30"
    @Published var quietEnd = "07:00"

    // 页面状态
    @Published var homeWeek = 0
    @Published var review = ZYReviewState(queue: [])
    @Published var filter = ZYMistakeFilter()
    @Published var mistakesTab = ZYMistakesTab.list
    @Published var selectedMistake: String? = "m1"
    @Published var shownAnswers: Set<String> = []
    @Published var hintCounts: [String: Int] = [:]
    @Published var diagShown: Set<String> = []
    @Published var selectedPaper = "pp1"
    @Published var aiPanelMistake = true
    @Published var aiPanelReader = true
    @Published var cap = ZYCapture()
    @Published var captureHistory: [ZYCaptureHistoryEntry] = []
    @Published var tutorSession = "t1"
    @Published var tutorMode = ZYTutorMode.chat
    @Published var tutorDrafts: [String: String] = [:]
    @Published var assess = ZYAssessState()
    @Published var practice = ZYPractice()
    @Published var selectedKP = "kp3"
    @Published var graphList = false
    @Published var graphFilter: ZYStatus?
    @Published var libTab = ZYLibraryTab.book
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
    @Published var groupsTab = ZYGroupsTab.classes
    @Published var selectedAssignment = "a1"
    @Published var assignPicks: [String: Int] = [:]
    @Published var teachSelected = "ta1"
    @Published var teachStudent: Int?
    @Published var codesShown = false
    @Published var exportKind = ZYExportKind.mistakes
    @Published var exportScope = ZYExportScope.all
    @Published var exportKP = "kp3"
    @Published var exportAnswers = true
    @Published var exportBlank = true
    @Published var retestScope = ZYExportScope.unmastered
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
    let speaker = ZYSpeaker()

    /// 连接真实后端时不为 nil（见 ZYLive.swift）；nil 就是纯演示数据，测试和预览用这个
    let env: AppEnvironment?
    let libraryStorageURL: URL?
    let libraryTextRecognizer: (any OnDeviceTextRecognizing)?
    let tutorModelDefaults: UserDefaults
    @Published var liveReady = false
    @Published var liveBusy = false
    @Published var liveError: String?
    @Published var photos: [String: ZYImage] = [:]
    var photoTasks: [String: Task<Void, Never>] = [:]
    var libraryImportTasks: [String: Task<Void, Never>] = [:]
    var planIDs: [String: UUID] = [:]
    var liveOriginals: [String: Mistake] = [:]
    var liveSnapshots: [String: String] = [:]
    var reviewSubmitted: Set<String> = []
    var liveTutorLoaded = false
    var liveSessionIDs: Set<String> = []
    @Published var tutorModelOptions: [ZYTutorModelOption] = []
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
        review = ZYReviewState(queue: mistakes.filter(\.due).map(\.id))
        if env != nil { clearDemoLearningData() }
        loadImportedLibrary()
    }

    // MARK: 查找

    func kp(_ id: String) -> ZYKP {
        kps.first { $0.id == id } ?? kps.first ?? ZYKP(id: ZYMap.noKP, name: "未归类", mastery: 0, x: 400, y: 230)
    }
    func mistake(_ id: String) -> ZYMistake? { mistakes.first { $0.id == id } }
    func section(_ id: String) -> ZYSection { sections.first { $0.id == id } ?? sections[0] }
    func note(_ id: String) -> ZYNote? { notes.first { $0.id == id } }
    func question(_ id: String) -> ZYQuestion { bank.first { $0.id == id } ?? bank[0] }
    func newID(_ prefix: String) -> String { seq += 1; return "\(prefix)\(seq)" }

    /// 这个知识点及其所有下级知识点上的错题（图谱里点上级节点时要看到整条分支）
    func mistakes(inKP id: String) -> [ZYMistake] {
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
    func count(_ s: ZYStatus) -> Int { mistakes.filter { $0.status == s }.count }
    var weakKPs: [ZYKP] { kps.sorted { $0.mastery < $1.mastery } }
    func events(on day: Int) -> [ZYEvent] { events.filter { $0.day == day }.sorted { $0.start < $1.start } }
    var unreadCount: Int { notices.filter(\.unread).count }
    var usedAI: Int { usage.values.reduce(0, +) }

    func inBook(_ m: ZYMistake, _ b: ZYBook) -> Bool {
        b.smart ? (b.ruleStatus == nil || m.status == b.ruleStatus) && (b.ruleKP == nil || m.kp == b.ruleKP) : b.ids.contains(m.id)
    }

    // MARK: 外壳

    func go(_ p: ZYPage) {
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
                syncAt = "今天 \(ZYDate.hm(Date()))"
            }
        }
    }

    /// 「立即同步」：连后端时真的同步一轮，演示模式只播放动画
    func syncNow() {
        if isLive { liveSync() } else { touch() }
    }

    func confirm(_ title: String, _ message: String, label: String = "确认", danger: Bool = true, _ action: @escaping @MainActor () -> Void) {
        modal = .confirm(ZYConfirm(title: title, message: message, label: label, danger: danger, action: action))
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
    func openNotice(_ n: ZYNotice) {
        if let i = notices.firstIndex(where: { $0.id == n.id }) { notices[i].unread = false }
        go(n.page)
    }

    // MARK: 跳转

    func openMistake(_ id: String) {
        filter = ZYMistakeFilter()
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
    func open(_ link: ZYLink) {
        switch link.kind {
        case .section: openSection(link.id, flash: true)
        case .mistake: openMistake(link.id)
        case .note: openNote(link.id)
        case .file: libTab = .file; go(.library)
        }
    }
}

enum ZYExportKind: Hashable { case mistakes, report }
enum ZYExportScope: Hashable { case all, unmastered, due, kp }
