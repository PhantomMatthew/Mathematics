import Foundation

public enum CatalogSelectionError: Error, LocalizedError {
    case unavailableSubject
    case invalidKnowledgePoint

    public var errorDescription: String? {
        switch self {
        case .unavailableSubject: return "学科不可用，请同步知识目录后重新选择学科"
        case .invalidKnowledgePoint: return "知识点不可用或不属于当前学科，请重新选择"
        }
    }
}

/// 学科（db/migrations: subjects 表，catalog 域，仅下行）。
public struct Subject: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var name: String
    public var sortOrder: Int?

    public init(id: Int, name: String, sortOrder: Int? = nil) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
    }

    enum CodingKeys: String, CodingKey {
        case id, name
        case sortOrder = "sort_order"
    }
}

/// 知识点（openapi.yaml: KnowledgePoint，catalog 域，仅下行）。
public struct KnowledgePoint: Codable, Identifiable, Hashable, Sendable {
    public var id: Int64
    /// 编码，如 math.junior.9.2.1（SEED_FORMAT.md §5）
    public var code: String?
    public var subjectID: Int?
    public var parentID: Int64?
    public var name: String
    /// 层级：1章 2节 3知识点
    public var level: Int?
    /// 适用年级区间，如 [9, 9]
    public var gradeRange: [Int]?
    public var sortOrder: Int?
    /// 所属教材版本；旧数据/旧客户端下行可能缺省
    public var curriculumID: Int?

    public init(
        id: Int64,
        code: String? = nil,
        subjectID: Int? = nil,
        parentID: Int64? = nil,
        name: String,
        level: Int? = nil,
        gradeRange: [Int]? = nil,
        sortOrder: Int? = nil,
        curriculumID: Int? = nil
    ) {
        self.id = id
        self.code = code
        self.subjectID = subjectID
        self.parentID = parentID
        self.name = name
        self.level = level
        self.gradeRange = gradeRange
        self.sortOrder = sortOrder
        self.curriculumID = curriculumID
    }

    enum CodingKeys: String, CodingKey {
        case id, code, name, level
        case curriculumID = "curriculum_id"
        case subjectID = "subject_id"
        case parentID = "parent_id"
        case gradeRange = "grade_range"
        case sortOrder = "sort_order"
    }
}

/// 知识点关联边（db/migrations: knowledge_edges 表，catalog 域，仅下行）。
public struct KnowledgeEdge: Codable, Identifiable, Hashable, Sendable {
    public var id: Int64
    public var fromKp: Int64?
    public var toKp: Int64?
    /// PREREQUISITE / RELATED / EXTENDS
    public var type: String?
    public var weight: Double?

    public init(id: Int64, fromKp: Int64? = nil, toKp: Int64? = nil, type: String? = nil, weight: Double? = nil) {
        self.id = id
        self.fromKp = fromKp
        self.toKp = toKp
        self.type = type
        self.weight = weight
    }

    enum CodingKeys: String, CodingKey {
        case id, type, weight
        case fromKp = "from_kp"
        case toKp = "to_kp"
    }
}

/// 知识地图染色状态（openapi.yaml: KnowledgeNode.overlay.status）。
public enum KnowledgeOverlayStatus: String, Codable, Sendable {
    case mastered = "MASTERED"
    case hasMistakes = "HAS_MISTAKES"
    case weak = "WEAK"
    case untouched = "UNTOUCHED"
}

/// 知识点染色统计（本地由 mistakes 表 kp_ids + mastery 计算，断网可用 §9.3）。
/// 注意：服务端 GetTree 返回的 overlay 是权威（WEAK 由 weakness_score 判定），
/// 本地版只是离线降级近似：无错题 → UNTOUCHED；有未掌握 → WEAK；否则 MASTERED。
public struct KnowledgeOverlayStat: Hashable, Sendable {
    public var mistakeCount: Int
    public var unmasteredCount: Int
    public var status: KnowledgeOverlayStatus

    public init(mistakeCount: Int, unmasteredCount: Int) {
        self.mistakeCount = mistakeCount
        self.unmasteredCount = unmasteredCount
        if mistakeCount == 0 {
            self.status = .untouched
        } else if unmasteredCount > 0 {
            self.status = .weak
        } else {
            self.status = .mastered
        }
    }
}

// MARK: - 学科 → 知识点树（本地渲染模型，等价 proto KnowledgeNode 树）

/// 知识点树节点（children 由 parent_id 自关联展开，递归 CTE 的本地版）
public struct KnowledgeNode: Identifiable, Hashable, Sendable {
    public var point: KnowledgePoint
    public var children: [KnowledgeNode]

    public var id: Int64 { point.id }

    public init(point: KnowledgePoint, children: [KnowledgeNode] = []) {
        self.point = point
        self.children = children
    }
}

/// 单学科的知识树（subject + 顶级节点列表）
public struct SubjectTree: Identifiable, Hashable, Sendable {
    public var subject: Subject
    /// 顶级节点（parent_id 为空或父节点不在本学科的点，宽松兜底不丢数据）
    public var roots: [KnowledgeNode]

    public var id: Int { subject.id }

    public init(subject: Subject, roots: [KnowledgeNode]) {
        self.subject = subject
        self.roots = roots
    }
}
