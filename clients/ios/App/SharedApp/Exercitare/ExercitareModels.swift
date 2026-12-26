import Foundation
import SwiftUI

// MARK: - 日期辅助

enum ExercitareDate {
    static func offset(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: n, to: Date()) ?? Date() }
    static func md(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 1)月\(c.day ?? 1)日"
    }
    static func md(_ n: Int) -> String { md(offset(n)) }
    static func weekday(_ d: Date) -> String {
        "周" + ["日", "一", "二", "三", "四", "五", "六"][(Calendar.current.component(.weekday, from: d) - 1) % 7]
    }
    static func hm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
    /// 周一为 0
    static var todayIndex: Int { (Calendar.current.component(.weekday, from: Date()) + 5) % 7 }
    static func minutes(_ hm: String) -> Int {
        let p = hm.split(separator: ":").compactMap { Int($0) }
        return p.count == 2 ? p[0] * 60 + p[1] : 0
    }
    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }
}

// MARK: - 错题与知识点

enum ExercitareStatus: String, Codable, CaseIterable, Hashable {
    case u, r, m
    var label: String {
        switch self {
        case .u: "未掌握"
        case .r: "复习中"
        case .m: "已掌握"
        }
    }
}

struct ExercitareKP: Identifiable, Hashable {
    let id: String
    let name: String
    let mastery: Int
    let x: CGFloat
    let y: CGFloat
    var status: ExercitareStatus { mastery >= 80 ? .m : mastery >= 50 ? .r : .u }
}

struct ExercitareHistory: Codable, Hashable, Identifiable {
    var id = UUID()
    var date: String
    var type: String
    var result: String
}

struct ExercitareMistake: Identifiable, Codable, Hashable {
    var id: String
    var kp: String
    var stem: String
    var mine: String
    var answer: String
    var solution: String
    var hints: [String]
    var causes: [String]
    var tags: [String]
    var difficulty: Int
    var source: String
    var createdAt: String
    var status: ExercitareStatus
    var due: Bool
    var interval: Int
    var history: [ExercitareHistory]
    /// 连接真实后端时才有：原图在服务端的对象键、对应的复习计划
    var images: [String] = []
    var planID: String?

    enum CodingKeys: String, CodingKey {
        case id, kp, stem, mine, answer, solution, hints, causes, tags, difficulty, source, createdAt, status, due, interval, history
    }
}

struct ExercitareTag: Identifiable, Codable, Hashable {
    var id: String
    var name: String
}

struct ExercitareQuestion: Identifiable, Hashable {
    let id: String
    let kp: String
    let stem: String
    /// 第一项是正确选项，展示时打乱
    let options: [String]
    let explanation: String
}

/// 笔记本：手动挑选，或按规则自动收录
struct ExercitareBook: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var smart: Bool
    var ids: [String] = []
    var ruleStatus: ExercitareStatus?
    var ruleKP: String?
}

enum ExercitarePaperMark: String, Codable, Hashable { case pending, ok, no, skip }

struct ExercitarePaperItem: Codable, Hashable {
    var q: String
    var mark: ExercitarePaperMark
    var mistakeID: String?
}

struct ExercitarePaper: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var kind: String
    var at: String
    var items: [ExercitarePaperItem]
}

// MARK: - 教材、笔记、资料

struct ExercitareSection: Identifiable, Hashable, Codable {
    let id: String
    let no: String
    let title: String
    let page: Int
    var read: Bool
    let lead: String
    let paras: [String]
    let figure: Bool
    let asks: [String]
    let coach: String
    var fileID: String? = nil
    var isImported: Bool { fileID != nil }
    var keySentence: String { ExercitareText.keySentence(in: paras) }
}

enum ExercitareSourceKind: String, Codable, Hashable { case section, mistake, note, file }

struct ExercitareLink: Codable, Hashable {
    var kind: ExercitareSourceKind
    var id: String
}

struct ExercitareNote: Identifiable, Codable, Hashable {
    var id: String
    var title: String
    var body: String
    var at: String
    var link: ExercitareLink?
}

struct ExercitareFile: Identifiable, Hashable, Codable {
    let id: String
    var name: String
    var isImage: Bool
    var size: String
    var progress: Int
    var paragraphs: [String] = []
    var isTextbook = false
    var failure: String? = nil
    var imageData: Data? = nil
}

// MARK: - AI 导师

struct ExercitareMessage: Identifiable, Hashable {
    enum Role { case user, assistant }
    let id = UUID()
    var role: Role
    var text: String
    var cites: [ExercitareLink] = []
    var savedNote: String?
    var uncertainty: String?
    var provider: String?
    var model: String?
}

struct ExercitareTutorModelOption: Identifiable, Hashable {
    let id: String
    let label: String
    let provider: String
    let model: String
}

struct ExercitareSession: Identifiable, Hashable {
    let id: String
    var title: String
    var sources: [ExercitareLink]
    var messages: [ExercitareMessage] = []
    var stage = 0
    var reveal = false
    var busy = false
    var routeID: String = ""
    /// 贴在错题或教材旁的面板对话：「mistake:m1」「section:s32」
    var context: String?
}

struct ExercitareDiag: Hashable {
    let cause: String
    let text: String
}

struct ExercitareRubricItem: Identifiable, Hashable {
    let id: UUID
    var criterion: String
    var max: Int

    init(id: UUID = UUID(), criterion: String, max: Int) {
        self.id = id
        self.criterion = criterion
        self.max = max
    }
}

struct ExercitareAssessStep: Hashable {
    var points: Int?
    var evidence: String
    var feedback: String
}

struct ExercitareAssessScriptItem: Hashable {
    let criterion: String
    let max: Int
    let evidence: String
    let points: Int
    let feedback: String
}

struct ExercitareAssessScript: Hashable {
    let text: String
    let rubric: [ExercitareAssessScriptItem]
}

struct ExercitareAssessState {
    var step = 1
    var mistakeID = ""
    var remoteID: String?
    var text = ""
    var confirmed = false
    var rubric: [ExercitareRubricItem] = []
    var result: [ExercitareAssessStep]?
    var review: [Int] = []
    var note = ""
    var decision = "revised"
    var busy = false
    var saved = false
}

// MARK: - 计划、统计

enum ExercitareEventType: String, Codable, Hashable, CaseIterable {
    case review, practice, read, note, `class`, compete
    var label: String {
        switch self {
        case .review: "复习"
        case .practice: "练习"
        case .read: "阅读"
        case .note: "笔记"
        case .class: "作业"
        case .compete: "竞赛"
        }
    }
    var tone: ExercitareTone {
        switch self {
        case .review: .yellow
        case .practice: .blue
        case .read: .green
        case .note: .neutral
        case .class: .pink
        case .compete: .blue
        }
    }
    var accent: Color {
        switch self {
        case .review: Color(hex: 0xE89C0C)
        case .practice: ExercitareTheme.blue
        case .read: Color(hex: 0x1FAA5C)
        case .note: Color(hex: 0x7A7E8B)
        case .class: ExercitareTheme.pink
        case .compete: Color(hex: 0x5A5FD6)
        }
    }
    var fill: Color {
        switch self {
        case .review: ExercitareTheme.yellow
        case .practice: Color(hex: 0xD3E5FC)
        case .read: Color(hex: 0xD6F3E1)
        case .note: Color(hex: 0xE8EAEF)
        case .class: Color(hex: 0xFFDFE9)
        case .compete: Color(hex: 0xE2E4FA)
        }
    }
}

struct ExercitareEvent: Identifiable, Codable, Hashable {
    var id: String
    var day: Int
    var start: String
    var end: String
    var title: String
    var type: ExercitareEventType
    var done: Bool
    var sectionID: String?
}

struct ExercitareDayTime: Hashable {
    var review: Int
    var practice: Int
    var read: Int
    var total: Int { review + practice + read }
}

struct ExercitarePracticeRecord: Identifiable, Hashable {
    let id: String
    let title: String
    let kp: String
    let count: Int
    let correct: Int
    let date: String
}

struct ExercitareFocusRecord: Identifiable, Hashable {
    let id = UUID()
    let seconds: Int
    let at: String
}

struct ExercitareNotice: Identifiable, Hashable {
    let id: String
    let symbol: String
    let title: String
    let body: String
    let time: String
    let page: ExercitarePage
    var unread: Bool
}

struct ExercitareComp: Identifiable, Hashable {
    let id: String
    let category: String
    let level: Int
    let title: String
    let question: String
    let hints: [String]
    let solution: String
    var done: Bool
}

// MARK: - 班级与家庭

struct ExercitareClass: Identifiable, Hashable {
    let id: String
    let name: String
    let teacher: String
    let count: Int
}

enum ExercitareAssignState: Hashable { case todo, submitted, graded
    var label: String {
        switch self {
        case .todo: "待完成"
        case .submitted: "已提交"
        case .graded: "已批改"
        }
    }
    var tone: ExercitareTone {
        switch self {
        case .todo: .pink
        case .submitted: .yellow
        case .graded: .green
        }
    }
}

struct ExercitareAssignment: Identifiable, Hashable {
    let id: String
    let classID: String
    let title: String
    let due: String
    var state: ExercitareAssignState
    var questions: [String] = []
    var score: String?
    var note: String?
}

struct ExercitareProposal: Identifiable, Hashable {
    let id: String
    let from: String
    let text: String
    let title: String
    var minutes: Int
    var state: State = .new
    enum State: Hashable { case new, accepted, declined }
}

struct ExercitareFamilyMember: Identifiable, Hashable {
    let id: String
    let name: String
    let role: String
    let since: String
}

struct ExercitareFamily: Hashable {
    var members: [ExercitareFamilyMember]
    var share: [String: Bool]
    var code = ""
    var proposals: [ExercitareProposal]
    var username: String
    var recoveryCodes: [String] = []
}

struct ExercitareTeachSub: Identifiable, Hashable {
    let id = UUID()
    let name: String
    var state: ExercitareAssignState
    var picks: [Int] = []
    var score: String?
    var note: String?
}

struct ExercitareTeachAssignment: Identifiable, Hashable {
    let id: String
    var title: String
    var due: String
    var questions: [String]
    var subs: [ExercitareTeachSub]
    var reminded = false
}

// MARK: - 模型设置

struct ExercitareProvider: Identifiable, Hashable {
    let id: String
    let name: String
    let short: String
    let local: Bool
    var url: String
    var key = ""
    let models: [String]
    var on: Bool
    var test: ExercitareTestResult?
    var installed: [String]?

    var ready: Bool { on && (local || !key.trimmingCharacters(in: .whitespaces).isEmpty) }
}

struct ExercitareTestResult: Hashable {
    enum State: Hashable { case busy, ok, warn, bad, skip }
    var state: State
    var message: String
}

struct ExercitareRoute: Hashable {
    var provider: String
    var model: String
    var tag: String { "\(provider)|\(model)" }
    init(_ provider: String, _ model: String) { self.provider = provider; self.model = model }
    init?(tag: String) {
        let p = tag.components(separatedBy: "|")
        guard p.count == 2 else { return nil }
        self.init(p[0], p[1])
    }
}

enum ExercitareTask: String, CaseIterable, Hashable {
    case tutor, grade, gen, verify, tag
    var label: String {
        switch self {
        case .tutor: "辅导对话"
        case .grade: "分步评估与判分"
        case .gen: "变式出题"
        case .verify: "交叉验证"
        case .tag: "知识点标注"
        }
    }
}

enum ExercitareUsage: String, CaseIterable, Hashable {
    case tutor, grade, gen, diag, plan
    var label: String {
        switch self {
        case .tutor: "辅导对话"
        case .grade: "分步评估"
        case .gen: "练习生成"
        case .diag: "错因分析"
        case .plan: "计划建议"
        }
    }
}

struct ExercitareEmbedConfig: Hashable {
    var model = "lm"
    var chunk = 400
    var topK = 4
    var updatedAt = "今天 08:12"
    var progress = 0
    var stale = false
}

// MARK: - 页面

enum ExercitarePage: String, CaseIterable, Hashable, Identifiable {
    case home, review, mistakes, capture, tutor, practice, graph, library, plan, stats, compete, groups, settings, models
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "学习首页"
        case .review: "今日复习"
        case .mistakes: "错题本"
        case .capture: "录入错题"
        case .tutor: "AI 导师"
        case .practice: "智能练习"
        case .graph: "知识图谱"
        case .library: "资料库"
        case .plan: "学习计划"
        case .stats: "学习报告"
        case .compete: "竞赛训练"
        case .groups: "班级与家庭"
        case .settings: "设置"
        case .models: "模型设置"
        }
    }

    var symbol: String {
        switch self {
        case .home: "square.grid.2x2"
        case .review: "checkmark.circle"
        case .mistakes: "book.closed"
        case .capture: "camera"
        case .tutor: "sparkles"
        case .practice: "pencil"
        case .graph: "point.3.connected.trianglepath.dotted"
        case .library: "books.vertical"
        case .plan: "calendar"
        case .stats: "chart.xyaxis.line"
        case .compete: "trophy"
        case .groups: "person.2"
        case .settings: "gearshape"
        case .models: "cpu"
        }
    }

    static let navigation: [ExercitarePage] = [.home, .review, .mistakes, .capture, .tutor, .practice, .graph, .library, .plan, .stats, .compete, .groups]
}

// MARK: - 备份

struct ExercitareBackup: Codable {
    var app = "exercitare-prototype"
    var version = 1
    var exportedAt = ISO8601DateFormatter().string(from: Date())
    var mistakes: [ExercitareMistake]
    var notes: [ExercitareNote]
    var tags: [ExercitareTag]
    var books: [ExercitareBook]?
    var papers: [ExercitarePaper]?
    var events: [ExercitareEvent]?

    enum CodingKeys: String, CodingKey {
        case app, version, exportedAt = "exported_at", mistakes, notes, tags, books, papers, events
    }
}
