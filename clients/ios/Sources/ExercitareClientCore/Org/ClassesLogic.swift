import Foundation

/// 邀请码输入规整：去空白、转大写（服务端 8 位大写码，invite.Normalize 同口径）。
public enum InviteCodeInput {
    public static func normalize(_ raw: String) -> String {
        raw.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
    }

    public static func isPlausible(_ raw: String) -> Bool {
        normalize(raw).count >= 6
    }
}

/// 加入班级流程状态（预览 → 明确同意 → 加入）。
/// 学生班级码必须 consent=true（= 同意向老师共享聚合学习统计）；同意开关默认关，绝不预勾。
public struct JoinInviteState: Equatable, Sendable {
    public var code = ""
    public var consent = false
    public var preview: InvitePreview?

    public init() {}

    public var normalizedCode: String { InviteCodeInput.normalize(code) }

    public var canPreview: Bool { InviteCodeInput.isPlausible(code) }

    /// 邀请码状态可加入且尚未入班；需要同意时必须已勾选
    public var canJoin: Bool {
        guard let preview, preview.status == InviteStatus.active.rawValue, !preview.alreadyMember else { return false }
        return !preview.requiresConsent || consent
    }

    /// 实际发给服务端的 consent：不需要同意的邀请码（教师/组织级）不带
    public var consentToSend: Bool? {
        guard let preview, preview.requiresConsent else { return nil }
        return consent
    }

    /// 预览不可加入时的原因文案
    public var blockedReason: String? {
        guard let preview else { return nil }
        if preview.alreadyMember { return OrgErrorMessages.message(forCode: "ALREADY_MEMBER") }
        switch InviteStatus(rawValue: preview.status) {
        case .expired: return OrgErrorMessages.message(forCode: "INVITE_EXPIRED")
        case .revoked: return OrgErrorMessages.message(forCode: "INVITE_REVOKED")
        case .exhausted: return OrgErrorMessages.message(forCode: "INVITE_EXHAUSTED")
        default: return nil
        }
    }

    public mutating func codeChanged() {
        preview = nil
        consent = false
    }
}

/// 角色感知：决定班级页展示哪些教师端入口。
public struct ClassesRoleSummary: Equatable, Sendable {
    public var isStaff: Bool
    public var isOrgAdmin: Bool

    public init(orgs: [Org], classes: [SchoolClass]) {
        isOrgAdmin = orgs.contains { $0.isAdmin }
        isStaff = orgs.contains { $0.isStaff } || classes.contains { $0.isTeacher }
    }

    /// 在某班级内能否执行教师操作（班级教师，或所属组织的管理员）
    public static func canManage(_ cls: SchoolClass, orgs: [Org]) -> Bool {
        cls.isTeacher || orgs.contains { $0.id == cls.orgID && $0.isAdmin }
    }

    /// 班级所属组织是否已归档（只读：禁用新建班级/邀请码）
    public static func isArchived(_ cls: SchoolClass, orgs: [Org]) -> Bool {
        orgs.contains { $0.id == cls.orgID && $0.archived }
    }

    /// 能否签发教师邀请码（仅组织管理员）
    public static func canInviteTeacher(_ cls: SchoolClass, orgs: [Org]) -> Bool {
        orgs.contains { $0.id == cls.orgID && $0.isAdmin }
    }
}

/// 学生「我的作业」展示辅助
public enum AssignmentPresentation {
    public static func statusText(_ student: AssignmentStudent?, withdrawn: Bool = false) -> String {
        if withdrawn { return "已撤回" }
        guard let student else { return "未知" }
        if student.isFailed { return OrgErrorMessages.failCodeMessage(student.failCode) }
        switch student.practiceStatus {
        case "GENERATING": return "生成中"
        case "READY": return "待开始"
        case "IN_PROGRESS": return "进行中"
        case "FINISHED": return "已完成"
        default: return "已派发"
        }
    }

    public static func scoreText(_ student: AssignmentStudent?) -> String? {
        guard let score = student?.score else { return nil }
        return String(format: "%.0f 分", score)
    }

    /// 能否进入练习流程（有练习集且未派发失败）
    public static func practiceSetID(for assignment: Assignment) -> UUID? {
        guard !assignment.withdrawn, let row = assignment.myRow, !row.isFailed else { return nil }
        return row.practiceSetID
    }

    public static func isOverdue(_ assignment: Assignment, now: Date = Date()) -> Bool {
        guard !assignment.withdrawn, let due = assignment.dueAt else { return false }
        return due < now && assignment.myRow?.practiceStatus != "FINISHED"
    }
}

public enum ConsentResolver {
    /// 学生开关初值：以班级对象的 my_share_mistake_detail 为准；旧服务端缺字段时回退本机缓存
    public static func initialShare(for cls: SchoolClass, cache: ConsentCache) -> Bool {
        cls.myShareMistakeDetail ?? cache.value(classID: cls.id)
    }
}

/// 学生错题明细共享开关的本机缓存：学生无法读取成员列表，服务端不返回自己的 share 状态，
/// 以最近一次成功设置为准；默认关闭（未设置过即未共享）。
public struct ConsentCache: @unchecked Sendable {
    private let defaults: UserDefaults
    private let prefix = "class.shareMistakeDetail."

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func value(classID: String) -> Bool {
        defaults.bool(forKey: prefix + classID)
    }

    public func set(_ value: Bool, classID: String) {
        defaults.set(value, forKey: prefix + classID)
    }

    public func clear(classID: String) {
        defaults.removeObject(forKey: prefix + classID)
    }
}
