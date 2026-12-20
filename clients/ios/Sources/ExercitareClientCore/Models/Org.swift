import Foundation

// 班级/教师端模型（openapi.yaml org 标签；proto/org/v1/org.proto）。
// 在线专用，不属于同步 SSOT。网关按 protojson 输出（EmitUnpopulated）：
// 未设置的时间戳为 null、字符串为 ""，因此所有字段按宽松方式解码。

enum LenientDecoding {
    static func int64<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int64? {
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return v }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int64(s) }
        return nil
    }

    static func int<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int {
        Int(int64(c, key) ?? 0)
    }

    static func string<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> String {
        (try? c.decodeIfPresent(String.self, forKey: key)) ?? ""
    }

    static func nonEmpty<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> String? {
        let s = string(c, key)
        return s.isEmpty ? nil : s
    }

    static func bool<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Bool {
        (try? c.decodeIfPresent(Bool.self, forKey: key)) ?? false
    }

    static func double<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return v }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Double(s) }
        return nil
    }

    static func date<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Date? {
        try? c.decodeIfPresent(Date.self, forKey: key)
    }
}

/// 组织内/班级内角色
public enum OrgRole {
    public static let orgAdmin = "ORG_ADMIN"
    public static let teacher = "TEACHER"
    public static let student = "STUDENT"

    /// 教师或组织管理员（可见教师端功能）
    public static func isStaff(_ role: String?) -> Bool {
        role == orgAdmin || role == teacher
    }

    public static func displayName(_ role: String?) -> String {
        switch role {
        case orgAdmin: return "管理员"
        case teacher: return "教师"
        case student: return "学生"
        default: return role ?? ""
        }
    }
}

public struct Org: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var orgType: String
    public var myRole: String
    public var createdAt: Date?
    /// 归档组织只读：创建班级/邀请码/改名会返回 409 ORG_ARCHIVED
    public var archived: Bool

    public init(id: String, name: String, orgType: String = "SCHOOL", myRole: String = "", createdAt: Date? = nil, archived: Bool = false) {
        self.archived = archived
        self.id = id
        self.name = name
        self.orgType = orgType
        self.myRole = myRole
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name
        case orgType = "org_type"
        case myRole = "my_role"
        case createdAt = "created_at"
        case archived
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        archived = (try? c.decodeIfPresent(Bool.self, forKey: .archived)) ?? false
        id = try c.decode(String.self, forKey: .id)
        name = LenientDecoding.string(c, .name)
        orgType = LenientDecoding.string(c, .orgType)
        myRole = LenientDecoding.string(c, .myRole)
        createdAt = LenientDecoding.date(c, .createdAt)
    }

    public var isAdmin: Bool { myRole == OrgRole.orgAdmin }
    public var isStaff: Bool { OrgRole.isStaff(myRole) }
}

public struct SchoolClass: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var orgID: String
    public var orgName: String
    public var name: String
    public var grade: Int
    public var subjectID: Int
    public var allowMistakeDetail: Bool
    public var archived: Bool
    /// TEACHER / STUDENT；ORG_ADMIN 非班级成员时为空
    public var myRole: String
    public var studentCount: Int
    public var teacherCount: Int
    public var createdAt: Date?
    /// 调用者自己的错题明细共享状态；旧服务端不返回时为 nil（回退本机缓存）
    public var myShareMistakeDetail: Bool?
    public var myStatsConsentAt: Date?

    public init(
        id: String, orgID: String = "", orgName: String = "", name: String, grade: Int = 0,
        subjectID: Int = 0, allowMistakeDetail: Bool = false, archived: Bool = false,
        myRole: String = "", studentCount: Int = 0, teacherCount: Int = 0, createdAt: Date? = nil,
        myShareMistakeDetail: Bool? = nil, myStatsConsentAt: Date? = nil
    ) {
        self.myShareMistakeDetail = myShareMistakeDetail
        self.myStatsConsentAt = myStatsConsentAt
        self.id = id
        self.orgID = orgID
        self.orgName = orgName
        self.name = name
        self.grade = grade
        self.subjectID = subjectID
        self.allowMistakeDetail = allowMistakeDetail
        self.archived = archived
        self.myRole = myRole
        self.studentCount = studentCount
        self.teacherCount = teacherCount
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, grade, archived
        case orgID = "org_id"
        case orgName = "org_name"
        case subjectID = "subject_id"
        case allowMistakeDetail = "allow_mistake_detail"
        case myRole = "my_role"
        case studentCount = "student_count"
        case teacherCount = "teacher_count"
        case createdAt = "created_at"
        case myShareMistakeDetail = "my_share_mistake_detail"
        case myStatsConsentAt = "my_stats_consent_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        myShareMistakeDetail = try? c.decodeIfPresent(Bool.self, forKey: .myShareMistakeDetail)
        myStatsConsentAt = LenientDecoding.date(c, .myStatsConsentAt)
        id = try c.decode(String.self, forKey: .id)
        orgID = LenientDecoding.string(c, .orgID)
        orgName = LenientDecoding.string(c, .orgName)
        name = LenientDecoding.string(c, .name)
        grade = LenientDecoding.int(c, .grade)
        subjectID = LenientDecoding.int(c, .subjectID)
        allowMistakeDetail = LenientDecoding.bool(c, .allowMistakeDetail)
        archived = LenientDecoding.bool(c, .archived)
        myRole = LenientDecoding.string(c, .myRole)
        studentCount = LenientDecoding.int(c, .studentCount)
        teacherCount = LenientDecoding.int(c, .teacherCount)
        createdAt = LenientDecoding.date(c, .createdAt)
    }

    public var isStudent: Bool { myRole == OrgRole.student }
    /// 班级内教师（组织管理员不是班级成员时 myRole 为空，由组织角色另行判定）
    public var isTeacher: Bool { myRole == OrgRole.teacher }
}

public struct OrgMember: Decodable, Identifiable, Hashable, Sendable {
    public var userID: String
    public var nickname: String
    public var grade: Int
    public var role: String
    public var statsConsentAt: Date?
    public var shareMistakeDetail: Bool
    public var joinedAt: Date?

    public var id: String { userID }

    public init(
        userID: String, nickname: String = "", grade: Int = 0, role: String = OrgRole.student,
        statsConsentAt: Date? = nil, shareMistakeDetail: Bool = false, joinedAt: Date? = nil
    ) {
        self.userID = userID
        self.nickname = nickname
        self.grade = grade
        self.role = role
        self.statsConsentAt = statsConsentAt
        self.shareMistakeDetail = shareMistakeDetail
        self.joinedAt = joinedAt
    }

    enum CodingKeys: String, CodingKey {
        case nickname, grade, role
        case userID = "user_id"
        case statsConsentAt = "stats_consent_at"
        case shareMistakeDetail = "share_mistake_detail"
        case joinedAt = "joined_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userID = try c.decode(String.self, forKey: .userID)
        nickname = LenientDecoding.string(c, .nickname)
        grade = LenientDecoding.int(c, .grade)
        role = LenientDecoding.string(c, .role)
        statsConsentAt = LenientDecoding.date(c, .statsConsentAt)
        shareMistakeDetail = LenientDecoding.bool(c, .shareMistakeDetail)
        joinedAt = LenientDecoding.date(c, .joinedAt)
    }

    public var displayName: String { nickname.isEmpty ? "未命名" : nickname }
}

public enum InviteStatus: String, Sendable {
    case active = "ACTIVE"
    case expired = "EXPIRED"
    case revoked = "REVOKED"
    case exhausted = "EXHAUSTED"
}

public struct Invite: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    /// 8 位大写码
    public var code: String
    public var orgID: String
    public var classID: String?
    public var role: String
    public var status: String
    public var maxUses: Int
    public var useCount: Int
    public var expiresAt: Date?

    public init(
        id: String, code: String, orgID: String = "", classID: String? = nil, role: String = OrgRole.student,
        status: String = "ACTIVE", maxUses: Int = 0, useCount: Int = 0, expiresAt: Date? = nil
    ) {
        self.id = id
        self.code = code
        self.orgID = orgID
        self.classID = classID
        self.role = role
        self.status = status
        self.maxUses = maxUses
        self.useCount = useCount
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case id, code, role, status
        case orgID = "org_id"
        case classID = "class_id"
        case maxUses = "max_uses"
        case useCount = "use_count"
        case expiresAt = "expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        code = LenientDecoding.string(c, .code)
        orgID = LenientDecoding.string(c, .orgID)
        classID = LenientDecoding.nonEmpty(c, .classID)
        role = LenientDecoding.string(c, .role)
        status = LenientDecoding.string(c, .status)
        maxUses = LenientDecoding.int(c, .maxUses)
        useCount = LenientDecoding.int(c, .useCount)
        expiresAt = LenientDecoding.date(c, .expiresAt)
    }

    public var isActive: Bool { status == InviteStatus.active.rawValue }
}

/// 邀请码预览（GET /invites/{code}，加入前展示）
public struct InvitePreview: Decodable, Hashable, Sendable {
    public var orgName: String
    /// 组织级邀请为空
    public var className: String
    public var role: String
    public var teacherNicknames: [String]
    public var status: String
    public var requiresConsent: Bool
    public var sharedWithTeacher: [String]
    public var alreadyMember: Bool

    public init(
        orgName: String = "", className: String = "", role: String = OrgRole.student,
        teacherNicknames: [String] = [], status: String = "ACTIVE", requiresConsent: Bool = false,
        sharedWithTeacher: [String] = [], alreadyMember: Bool = false
    ) {
        self.orgName = orgName
        self.className = className
        self.role = role
        self.teacherNicknames = teacherNicknames
        self.status = status
        self.requiresConsent = requiresConsent
        self.sharedWithTeacher = sharedWithTeacher
        self.alreadyMember = alreadyMember
    }

    enum CodingKeys: String, CodingKey {
        case role, status
        case orgName = "org_name"
        case className = "class_name"
        case teacherNicknames = "teacher_nicknames"
        case requiresConsent = "requires_consent"
        case sharedWithTeacher = "shared_with_teacher"
        case alreadyMember = "already_member"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        orgName = LenientDecoding.string(c, .orgName)
        className = LenientDecoding.string(c, .className)
        role = LenientDecoding.string(c, .role)
        teacherNicknames = (try? c.decodeIfPresent([String].self, forKey: .teacherNicknames)) ?? []
        status = LenientDecoding.string(c, .status)
        requiresConsent = LenientDecoding.bool(c, .requiresConsent)
        sharedWithTeacher = (try? c.decodeIfPresent([String].self, forKey: .sharedWithTeacher)) ?? []
        alreadyMember = LenientDecoding.bool(c, .alreadyMember)
    }

    public var title: String { className.isEmpty ? orgName : "\(orgName) · \(className)" }
}

public struct JoinResult: Decodable, Hashable, Sendable {
    public var orgID: String
    public var classID: String?
    public var role: String

    public init(orgID: String, classID: String? = nil, role: String) {
        self.orgID = orgID
        self.classID = classID
        self.role = role
    }

    enum CodingKeys: String, CodingKey {
        case role
        case orgID = "org_id"
        case classID = "class_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        orgID = LenientDecoding.string(c, .orgID)
        classID = LenientDecoding.nonEmpty(c, .classID)
        role = LenientDecoding.string(c, .role)
    }
}

public struct ClassKpWeakness: Decodable, Identifiable, Hashable, Sendable {
    public var kpID: Int64
    public var kpName: String
    public var studentsAffected: Int
    public var mistakeCount: Int
    public var unmasteredCount: Int
    public var totalLapses: Int
    public var weaknessScore: Double

    public var id: Int64 { kpID }

    public init(
        kpID: Int64, kpName: String, studentsAffected: Int = 0, mistakeCount: Int = 0,
        unmasteredCount: Int = 0, totalLapses: Int = 0, weaknessScore: Double = 0
    ) {
        self.kpID = kpID
        self.kpName = kpName
        self.studentsAffected = studentsAffected
        self.mistakeCount = mistakeCount
        self.unmasteredCount = unmasteredCount
        self.totalLapses = totalLapses
        self.weaknessScore = weaknessScore
    }

    enum CodingKeys: String, CodingKey {
        case kpID = "kp_id"
        case kpName = "kp_name"
        case studentsAffected = "students_affected"
        case mistakeCount = "mistake_count"
        case unmasteredCount = "unmastered_count"
        case totalLapses = "total_lapses"
        case weaknessScore = "weakness_score"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kpID = LenientDecoding.int64(c, .kpID) ?? 0
        kpName = LenientDecoding.string(c, .kpName)
        studentsAffected = LenientDecoding.int(c, .studentsAffected)
        mistakeCount = LenientDecoding.int(c, .mistakeCount)
        unmasteredCount = LenientDecoding.int(c, .unmasteredCount)
        totalLapses = LenientDecoding.int(c, .totalLapses)
        weaknessScore = LenientDecoding.double(c, .weaknessScore) ?? 0
    }
}

/// 班级聚合统计（恒聚合，不含个人明细）
public struct ClassStats: Decodable, Hashable, Sendable {
    public var classID: String
    public var windowDays: Int
    public var studentCount: Int
    public var totalMistakes: Int
    public var unmasteredMistakes: Int
    public var newMistakes: Int
    public var masteredInWindow: Int
    public var reviewsDone: Int
    public var studentsReviewed: Int
    /// 窗口内有复习的学生占比 0...1
    public var reviewParticipationRate: Double
    public var overdueReviews: Int
    public var weakKps: [ClassKpWeakness]
    public var aggregateOnly: Bool
    /// 在册学生数低于 minCohort：服务端只返回总量，weak_kps 为空、参与率为 0
    public var suppressed: Bool
    public var minCohort: Int
    /// 防差分：统计来自按日冻结的快照（缺省 = 旧服务端）
    public var snapshotAt: Date?
    /// 仅入班满该天数的成员计入（0 = 未提供）
    public var minTenureDays: Int
    /// 人数（students_affected / students_reviewed）已按 roundingStep 取整，为近似值
    public var countsRounded: Bool
    public var roundingStep: Int

    enum CodingKeys: String, CodingKey {
        case suppressed
        case snapshotAt = "snapshot_at"
        case minTenureDays = "min_tenure_days"
        case countsRounded = "counts_rounded"
        case roundingStep = "rounding_step"
        case minCohort = "min_cohort"
        case classID = "class_id"
        case windowDays = "window_days"
        case studentCount = "student_count"
        case totalMistakes = "total_mistakes"
        case unmasteredMistakes = "unmastered_mistakes"
        case newMistakes = "new_mistakes"
        case masteredInWindow = "mastered_in_window"
        case reviewsDone = "reviews_done"
        case studentsReviewed = "students_reviewed"
        case reviewParticipationRate = "review_participation_rate"
        case overdueReviews = "overdue_reviews"
        case weakKps = "weak_kps"
        case aggregateOnly = "aggregate_only"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        classID = LenientDecoding.string(c, .classID)
        windowDays = LenientDecoding.int(c, .windowDays)
        studentCount = LenientDecoding.int(c, .studentCount)
        totalMistakes = LenientDecoding.int(c, .totalMistakes)
        unmasteredMistakes = LenientDecoding.int(c, .unmasteredMistakes)
        newMistakes = LenientDecoding.int(c, .newMistakes)
        masteredInWindow = LenientDecoding.int(c, .masteredInWindow)
        reviewsDone = LenientDecoding.int(c, .reviewsDone)
        studentsReviewed = LenientDecoding.int(c, .studentsReviewed)
        reviewParticipationRate = LenientDecoding.double(c, .reviewParticipationRate) ?? 0
        overdueReviews = LenientDecoding.int(c, .overdueReviews)
        weakKps = (try? c.decodeIfPresent([ClassKpWeakness].self, forKey: .weakKps)) ?? []
        aggregateOnly = (try? c.decodeIfPresent(Bool.self, forKey: .aggregateOnly)) ?? true
        suppressed = (try? c.decodeIfPresent(Bool.self, forKey: .suppressed)) ?? false
        minCohort = LenientDecoding.int(c, .minCohort)
        snapshotAt = LenientDecoding.date(c, .snapshotAt)
        minTenureDays = LenientDecoding.int(c, .minTenureDays)
        countsRounded = LenientDecoding.bool(c, .countsRounded)
        roundingStep = LenientDecoding.int(c, .roundingStep)
    }

    public init(
        classID: String = "", windowDays: Int = 7, studentCount: Int = 0, totalMistakes: Int = 0,
        unmasteredMistakes: Int = 0, newMistakes: Int = 0, masteredInWindow: Int = 0, reviewsDone: Int = 0,
        studentsReviewed: Int = 0, reviewParticipationRate: Double = 0, overdueReviews: Int = 0,
        weakKps: [ClassKpWeakness] = [], aggregateOnly: Bool = true,
        suppressed: Bool = false, minCohort: Int = 0, snapshotAt: Date? = nil, minTenureDays: Int = 0,
        countsRounded: Bool = false, roundingStep: Int = 0
    ) {
        self.snapshotAt = snapshotAt
        self.minTenureDays = minTenureDays
        self.countsRounded = countsRounded
        self.roundingStep = roundingStep
        self.suppressed = suppressed
        self.minCohort = minCohort
        self.classID = classID
        self.windowDays = windowDays
        self.studentCount = studentCount
        self.totalMistakes = totalMistakes
        self.unmasteredMistakes = unmasteredMistakes
        self.newMistakes = newMistakes
        self.masteredInWindow = masteredInWindow
        self.reviewsDone = reviewsDone
        self.studentsReviewed = studentsReviewed
        self.reviewParticipationRate = reviewParticipationRate
        self.overdueReviews = overdueReviews
        self.weakKps = weakKps
        self.aggregateOnly = aggregateOnly
    }

    /// 被隐私阈值抑制时的提示；未抑制返回 nil
    public var suppressedNotice: String? {
        guard suppressed else { return nil }
        let n = minCohort > 0 ? "\(minCohort) 人" : "最低人数"
        return "班级参与同学不足 \(n)，为保护隐私仅显示总量"
    }

    /// 防差分提示：快照时间 / 入班满 N 天 / 人数近似；旧服务端无任何字段时返回 nil
    public var antiDifferencingNotice: String? {
        var parts: [String] = []
        if let snapshotAt {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            f.dateFormat = "yyyy-MM-dd HH:mm"
            parts.append("数据截至 \(f.string(from: snapshotAt))")
        }
        if minTenureDays > 0 { parts.append("仅统计入班满 \(minTenureDays) 天的成员") }
        if countsRounded {
            parts.append(roundingStep > 0 ? "人数为近似值（按 \(roundingStep) 取整）" : "人数为近似值")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "，")
    }

    /// 「62%」式复习参与率文案
    public var participationText: String {
        "\(Int((reviewParticipationRate * 100).rounded()))%"
    }
}

public struct AssignmentStudent: Decodable, Identifiable, Hashable, Sendable {
    /// 已退班/注销（匿名化）的学生为空
    public var userID: String?
    public var nickname: String
    /// ASSIGNED / FAILED
    public var status: String
    /// NO_SOURCE_MISTAKES / QUOTA_EXCEEDED / PRACTICE_ERROR
    public var failCode: String?
    public var practiceSetID: UUID?
    /// GENERATING / READY / IN_PROGRESS / FINISHED
    public var practiceStatus: String?
    public var score: Double?
    public var finishedAt: Date?
    public var answerShared: Bool

    public var id: String { userID ?? "anon-\(nickname)-\(practiceSetID?.uuidString ?? "")" }

    public init(
        userID: String? = nil, nickname: String = "", status: String = "ASSIGNED", failCode: String? = nil,
        practiceSetID: UUID? = nil, practiceStatus: String? = nil, score: Double? = nil, finishedAt: Date? = nil,
        answerShared: Bool = false
    ) {
        self.userID = userID
        self.nickname = nickname
        self.status = status
        self.failCode = failCode
        self.practiceSetID = practiceSetID
        self.practiceStatus = practiceStatus
        self.score = score
        self.finishedAt = finishedAt
        self.answerShared = answerShared
    }

    enum CodingKeys: String, CodingKey {
        case nickname, status, score
        case userID = "user_id"
        case failCode = "fail_code"
        case practiceSetID = "practice_set_id"
        case practiceStatus = "practice_status"
        case hasScore = "has_score"
        case finishedAt = "finished_at"
        case answerShared = "answer_shared"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userID = LenientDecoding.nonEmpty(c, .userID)
        nickname = LenientDecoding.string(c, .nickname)
        status = LenientDecoding.string(c, .status)
        failCode = LenientDecoding.nonEmpty(c, .failCode)
        practiceSetID = LenientDecoding.nonEmpty(c, .practiceSetID).flatMap(UUID.init(uuidString:))
        practiceStatus = LenientDecoding.nonEmpty(c, .practiceStatus)
        // has_score 缺省（旧网关）时只要 score 非 null 且已完成即视为有分
        let hasScore = (try? c.decodeIfPresent(Bool.self, forKey: .hasScore))
        let raw = LenientDecoding.double(c, .score)
        score = (hasScore ?? (practiceStatus == "FINISHED")) ? raw : nil
        finishedAt = LenientDecoding.date(c, .finishedAt)
        answerShared = LenientDecoding.bool(c, .answerShared)
    }

    public var isFailed: Bool { status == "FAILED" }
}

public struct AssignmentProgress: Decodable, Hashable, Sendable {
    public var total: Int
    public var assigned: Int
    public var failed: Int
    public var inProgress: Int
    public var finished: Int
    public var avgScore: Double
    public var scored: Int

    enum CodingKeys: String, CodingKey {
        case total, assigned, failed, finished, scored
        case inProgress = "in_progress"
        case avgScore = "avg_score"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        total = LenientDecoding.int(c, .total)
        assigned = LenientDecoding.int(c, .assigned)
        failed = LenientDecoding.int(c, .failed)
        inProgress = LenientDecoding.int(c, .inProgress)
        finished = LenientDecoding.int(c, .finished)
        avgScore = LenientDecoding.double(c, .avgScore) ?? 0
        scored = LenientDecoding.int(c, .scored)
    }

    public init(total: Int = 0, assigned: Int = 0, failed: Int = 0, inProgress: Int = 0,
                finished: Int = 0, avgScore: Double = 0, scored: Int = 0) {
        self.total = total
        self.assigned = assigned
        self.failed = failed
        self.inProgress = inProgress
        self.finished = finished
        self.avgScore = avgScore
        self.scored = scored
    }
}

public struct Assignment: Decodable, Identifiable, Hashable, Sendable {
    public var id: String
    public var classID: String
    public var className: String
    public var title: String
    public var kpID: Int64
    public var kpName: String
    public var perMistake: Int
    /// 0 = 不限
    public var timeLimitS: Int
    public var dueAt: Date?
    public var createdAt: Date?
    /// 教师视角
    public var progress: AssignmentProgress?
    /// 教师视角：全员；学生视角：仅本人；列表接口不返回
    public var students: [AssignmentStudent]
    /// 教师已撤回（缺省 false）
    public var withdrawn: Bool
    /// 教师视图：截止前多少小时提醒（nil = 旧服务端/学生视图未提供）
    public var reminderOffsetsHours: [Int]?
    public var kind: String
    public var bankPaperID: String
    public var bankPaperRevision: Int
    public var bankPaperTitle: String
    public var answerReviewEnabled: Bool
    public var maxTotal: Double

    public init(
        id: String, classID: String = "", className: String = "", title: String, kpID: Int64 = 0,
        kpName: String = "", perMistake: Int = 2, timeLimitS: Int = 0, dueAt: Date? = nil,
        createdAt: Date? = nil, progress: AssignmentProgress? = nil, students: [AssignmentStudent] = [],
        withdrawn: Bool = false, reminderOffsetsHours: [Int]? = nil, kind: String = "kp_variant",
        bankPaperID: String = "", bankPaperRevision: Int = 0, bankPaperTitle: String = "",
        answerReviewEnabled: Bool = false, maxTotal: Double = 0
    ) {
        self.reminderOffsetsHours = reminderOffsetsHours
        self.withdrawn = withdrawn
        self.id = id
        self.classID = classID
        self.className = className
        self.title = title
        self.kpID = kpID
        self.kpName = kpName
        self.perMistake = perMistake
        self.timeLimitS = timeLimitS
        self.dueAt = dueAt
        self.createdAt = createdAt
        self.progress = progress
        self.students = students
        self.kind = kind
        self.bankPaperID = bankPaperID
        self.bankPaperRevision = bankPaperRevision
        self.bankPaperTitle = bankPaperTitle
        self.answerReviewEnabled = answerReviewEnabled
        self.maxTotal = maxTotal
    }

    enum CodingKeys: String, CodingKey {
        case id, title, progress, students, withdrawn, kind
        case reminderOffsetsHours = "reminder_offsets_hours"
        case classID = "class_id"
        case className = "class_name"
        case kpID = "kp_id"
        case kpName = "kp_name"
        case perMistake = "per_mistake"
        case timeLimitS = "time_limit_s"
        case dueAt = "due_at"
        case createdAt = "created_at"
        case bankPaperID = "bank_paper_id"
        case bankPaperRevision = "bank_paper_revision"
        case bankPaperTitle = "bank_paper_title"
        case answerReviewEnabled = "answer_review_enabled"
        case maxTotal = "max_total"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        classID = LenientDecoding.string(c, .classID)
        className = LenientDecoding.string(c, .className)
        title = LenientDecoding.string(c, .title)
        kpID = LenientDecoding.int64(c, .kpID) ?? 0
        kpName = LenientDecoding.string(c, .kpName)
        perMistake = LenientDecoding.int(c, .perMistake)
        timeLimitS = LenientDecoding.int(c, .timeLimitS)
        dueAt = LenientDecoding.date(c, .dueAt)
        createdAt = LenientDecoding.date(c, .createdAt)
        withdrawn = LenientDecoding.bool(c, .withdrawn)
        reminderOffsetsHours = try? c.decodeIfPresent([Int].self, forKey: .reminderOffsetsHours)
        progress = try? c.decodeIfPresent(AssignmentProgress.self, forKey: .progress)
        students = (try? c.decodeIfPresent([AssignmentStudent].self, forKey: .students)) ?? []
        kind = LenientDecoding.string(c, .kind).isEmpty ? "kp_variant" : LenientDecoding.string(c, .kind)
        bankPaperID = LenientDecoding.string(c, .bankPaperID)
        bankPaperRevision = LenientDecoding.int(c, .bankPaperRevision)
        bankPaperTitle = LenientDecoding.string(c, .bankPaperTitle)
        answerReviewEnabled = LenientDecoding.bool(c, .answerReviewEnabled)
        maxTotal = LenientDecoding.double(c, .maxTotal) ?? 0
    }

    /// 学生视角下本人那一行
    public var myRow: AssignmentStudent? { students.first }

    /// 教师侧可重新派发的学生数（派发失败的行）
    public var failedCount: Int { students.filter(\.isFailed).count }
}

/// 布置作业请求（POST /classes/{id}/assignments）
public struct CreateAssignmentRequest: Encodable, Sendable {
    public var title: String
    public var kpID: Int64
    public var perMistake: Int?
    public var timeLimitS: Int?
    public var dueAt: Date?
    public var studentIDs: [String]?
    /// nil = 不传（服务端缺省 [24]）；[] = 不提醒；须有 dueAt
    public var reminderOffsetsHours: [Int]?

    public init(title: String, kpID: Int64, perMistake: Int? = nil, timeLimitS: Int? = nil,
                dueAt: Date? = nil, studentIDs: [String]? = nil, reminderOffsetsHours: [Int]? = nil) {
        self.reminderOffsetsHours = reminderOffsetsHours
        self.title = title
        self.kpID = kpID
        self.perMistake = perMistake
        self.timeLimitS = timeLimitS
        self.dueAt = dueAt
        self.studentIDs = studentIDs
    }

    enum CodingKeys: String, CodingKey {
        case title
        case kpID = "kp_id"
        case perMistake = "per_mistake"
        case timeLimitS = "time_limit_s"
        case dueAt = "due_at"
        case studentIDs = "student_ids"
        case reminderOffsetsHours = "reminder_offsets_hours"
    }
}
