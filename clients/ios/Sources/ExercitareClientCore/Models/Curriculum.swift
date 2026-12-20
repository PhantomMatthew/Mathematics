import Foundation

public enum CurriculumStage: String, CaseIterable, Sendable {
    case all = "", primary, junior, senior

    public var name: String {
        switch self {
        case .all: return "全部"
        case .primary: return "小学"
        case .junior: return "初中"
        case .senior: return "高中"
        }
    }

    public static func forGrade(_ grade: Int?) -> Self {
        switch grade ?? 0 {
        case 1...6: return .primary
        case 7...9: return .junior
        case 10...12: return .senior
        default: return .all
        }
    }

    public func matches(_ curriculum: Curriculum) -> Bool {
        self == .all || curriculum.stage == rawValue
    }
}

public struct CurriculumMetadata: Codable, Hashable, Sendable {
    public var version: String
    public var gradeMin: Int?
    public var gradeMax: Int?
    public var courseScope: String
    public var reviewStatus: String
    public var basedOn: String
    public var reviewedBy: String
    public var reviewedAt: String

    public init(version: String = "", gradeMin: Int? = nil, gradeMax: Int? = nil,
                courseScope: String = "", reviewStatus: String = "", basedOn: String = "",
                reviewedBy: String = "", reviewedAt: String = "") {
        self.version = version
        self.gradeMin = gradeMin
        self.gradeMax = gradeMax
        self.courseScope = courseScope
        self.reviewStatus = reviewStatus
        self.basedOn = basedOn
        self.reviewedBy = reviewedBy
        self.reviewedAt = reviewedAt
    }

    enum CodingKeys: String, CodingKey {
        case version
        case gradeMin = "grade_min", gradeMax = "grade_max", courseScope = "course_scope"
        case reviewStatus = "review_status", basedOn = "based_on"
        case reviewedBy = "reviewed_by", reviewedAt = "reviewed_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        gradeMin = try c.decodeIfPresent(Int.self, forKey: .gradeMin)
        gradeMax = try c.decodeIfPresent(Int.self, forKey: .gradeMax)
        courseScope = try c.decodeIfPresent(String.self, forKey: .courseScope) ?? ""
        reviewStatus = try c.decodeIfPresent(String.self, forKey: .reviewStatus) ?? ""
        basedOn = try c.decodeIfPresent(String.self, forKey: .basedOn) ?? ""
        reviewedBy = try c.decodeIfPresent(String.self, forKey: .reviewedBy) ?? ""
        reviewedAt = try c.decodeIfPresent(String.self, forKey: .reviewedAt) ?? ""
    }
}

/// 教材版本（openapi.yaml: Curriculum；catalog 域 entity_type=curriculum，仅下行）。
public struct Curriculum: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var subjectID: Int
    /// 如 junior-rjb
    public var code: String?
    public var name: String
    public var publisher: String?
    public var stage: String?
    public var sortOrder: Int?
    public var deprecated: Bool
    public var metadata: CurriculumMetadata?

    public init(
        id: Int, subjectID: Int, code: String? = nil, name: String,
        publisher: String? = nil, stage: String? = nil, sortOrder: Int? = nil, deprecated: Bool = false,
        metadata: CurriculumMetadata? = nil
    ) {
        self.id = id
        self.subjectID = subjectID
        self.code = code
        self.name = name
        self.publisher = publisher
        self.stage = stage
        self.sortOrder = sortOrder
        self.deprecated = deprecated
        self.metadata = metadata
    }

    enum CodingKeys: String, CodingKey {
        case id, code, name, publisher, stage, deprecated, metadata
        case subjectID = "subject_id"
        case sortOrder = "sort_order"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        subjectID = try c.decode(Int.self, forKey: .subjectID)
        code = try c.decodeIfPresent(String.self, forKey: .code)
        name = try c.decode(String.self, forKey: .name)
        publisher = try c.decodeIfPresent(String.self, forKey: .publisher)
        stage = try c.decodeIfPresent(String.self, forKey: .stage)
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder)
        deprecated = try c.decodeIfPresent(Bool.self, forKey: .deprecated) ?? false
        metadata = try c.decodeIfPresent(CurriculumMetadata.self, forKey: .metadata)
    }

    public var gradeSpan: ClosedRange<Int>? {
        if let min = metadata?.gradeMin, let max = metadata?.gradeMax,
           min >= 1, max <= 12, min <= max {
            return min...max
        }
        switch stage {
        case "primary": return 1...6
        case "junior": return 7...9
        case "senior": return 10...12
        default: return nil
        }
    }

    public func includesGrade(_ grade: Int?) -> Bool {
        guard let grade, (1...12).contains(grade), let gradeSpan else { return true }
        return gradeSpan.contains(grade)
    }

    public var gradeLabel: String {
        guard let gradeSpan else { return "年级范围未知" }
        return "\(gradeSpan.lowerBound)–\(gradeSpan.upperBound) 年级"
    }

    public var courseScopeLabel: String {
        switch metadata?.courseScope {
        case "core": return "课程框架"
        case "required": return "必修"
        case "elective": return "选修"
        case "mixed": return "含选修"
        default: return "课程范围未注明"
        }
    }

    public var isDraft: Bool {
        metadata?.reviewStatus == "draft" ||
            metadata?.version.lowercased().contains("-draft") == true ||
            code?.contains("-framework") == true ||
            ["框架", "待审核", "草案", "草稿"].contains(where: { name.contains($0) })
    }

    public var reviewLabel: String {
        isDraft ? "草案（待审核）" : metadata?.reviewStatus == "reviewed" ? "已审核" : "未审核"
    }

    /// 「人教版 · 初中」式副标题
    public var subtitle: String? {
        let parts = [publisher, Self.stageName(stage), gradeLabel, courseScopeLabel, reviewLabel,
                     metadata?.version.isEmpty == false ? "版本 \(metadata!.version)" : "版本未注明",
                     metadata?.basedOn.isEmpty == false ? "依据：\(metadata!.basedOn)" : nil,
                     metadata?.reviewedBy.isEmpty == false ? "审核标注：\(metadata!.reviewedBy)" : nil,
                     metadata?.reviewedAt.isEmpty == false ? "审核时间：\(metadata!.reviewedAt)" : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func stageName(_ stage: String?) -> String? {
        switch stage {
        case "primary": return "小学"
        case "junior": return "初中"
        case "senior": return "高中"
        default: return "学段未知"
        }
    }
}

/// 用户在某学科的教材版本选择（openapi.yaml: CurriculumSelection）。
public struct CurriculumSelection: Codable, Hashable, Sendable {
    public var subjectID: Int
    public var curriculumID: Int

    public init(subjectID: Int, curriculumID: Int) {
        self.subjectID = subjectID
        self.curriculumID = curriculumID
    }

    enum CodingKeys: String, CodingKey {
        case subjectID = "subject_id"
        case curriculumID = "curriculum_id"
    }
}

/// GET /knowledge/curricula：版本列表 + 当前用户各学科选择。
public struct CurriculaOverview: Codable, Hashable, Sendable {
    public var curricula: [Curriculum]
    public var selections: [CurriculumSelection]

    public init(curricula: [Curriculum], selections: [CurriculumSelection]) {
        self.curricula = curricula
        self.selections = selections
    }

    enum CodingKeys: String, CodingKey { case curricula, selections }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        curricula = try c.decodeIfPresent([Curriculum].self, forKey: .curricula) ?? []
        selections = try c.decodeIfPresent([CurriculumSelection].self, forKey: .selections) ?? []
    }

    /// 学科 → 已选版本（curriculum_id<=0 视为未选择）
    public var selectionBySubject: [Int: Int] {
        var result: [Int: Int] = [:]
        for s in selections where s.curriculumID > 0 { result[s.subjectID] = s.curriculumID }
        return result
    }
}

/// 跨版本对应关系
public enum KnowledgeMappingRelation: String, Codable, Hashable, Sendable {
    case equivalent = "EQUIVALENT"
    case partial = "PARTIAL"
    /// 未来新增的关系类型：宽松降级，不丢整条
    case other

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = KnowledgeMappingRelation(rawValue: raw) ?? .other
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public var displayName: String {
        switch self {
        case .equivalent: return "等价"
        case .partial: return "部分对应"
        case .other: return "相关"
        }
    }
}

/// 某知识点在其他教材版本中的对应知识点（GET /knowledge/points/{id}/mappings）。
public struct KnowledgePointMapping: Codable, Identifiable, Hashable, Sendable {
    public var kp: KnowledgePoint
    public var relation: KnowledgeMappingRelation
    public var weight: Double?

    public var id: Int64 { kp.id }

    public init(kp: KnowledgePoint, relation: KnowledgeMappingRelation, weight: Double? = nil) {
        self.kp = kp
        self.relation = relation
        self.weight = weight
    }
}

public struct KnowledgePointMappings: Codable, Hashable, Sendable {
    public var kpID: Int64
    public var mappings: [KnowledgePointMapping]

    public init(kpID: Int64, mappings: [KnowledgePointMapping]) {
        self.kpID = kpID
        self.mappings = mappings
    }

    enum CodingKeys: String, CodingKey {
        case kpID = "kp_id"
        case mappings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kpID = try c.decodeIfPresent(Int64.self, forKey: .kpID) ?? 0
        mappings = try c.decodeIfPresent([KnowledgePointMapping].self, forKey: .mappings) ?? []
    }

    /// EQUIVALENT 优先、weight 降序（服务端同序，离线本地来源时由此保证一致）
    public func sorted() -> KnowledgePointMappings {
        var copy = self
        copy.mappings.sort {
            let lhs = $0.relation == .equivalent ? 0 : 1
            let rhs = $1.relation == .equivalent ? 0 : 1
            if lhs != rhs { return lhs < rhs }
            return ($0.weight ?? 0) > ($1.weight ?? 0)
        }
        return copy
    }
}

/// catalog 同步下行的 kp_mapping 行（对称：每对只存一行，from_kp/to_kp 无方向语义）。
public struct KnowledgeMappingRecord: Codable, Identifiable, Hashable, Sendable {
    public var id: Int64
    public var fromKp: Int64
    public var toKp: Int64
    public var relation: KnowledgeMappingRelation
    public var weight: Double?

    public init(id: Int64, fromKp: Int64, toKp: Int64, relation: KnowledgeMappingRelation, weight: Double? = nil) {
        self.id = id
        self.fromKp = fromKp
        self.toKp = toKp
        self.relation = relation
        self.weight = weight
    }

    enum CodingKeys: String, CodingKey {
        case id, relation, weight
        case fromKp = "from_kp"
        case toKp = "to_kp"
    }
}

// MARK: - 知识树按教材版本过滤

public enum CurriculumFilter {
    /// 按用户已选教材版本过滤知识树；无选择或选中版本在本地无任何知识点时回退全部（不报错）。
    /// 非选中版本的节点被剔除，其下属于选中版本的后代上提到最近的保留祖先下。
    public static func filter(_ forest: [SubjectTree], selections: [Int: Int]) -> [SubjectTree] {
        forest.map { tree in
            guard let selected = selections[tree.subject.id], selected > 0 else { return tree }
            let roots = prune(tree.roots, keeping: selected)
            return roots.isEmpty ? tree : SubjectTree(subject: tree.subject, roots: roots)
        }
    }

    private static func prune(_ nodes: [KnowledgeNode], keeping curriculumID: Int) -> [KnowledgeNode] {
        nodes.flatMap { node -> [KnowledgeNode] in
            let children = prune(node.children, keeping: curriculumID)
            if node.point.curriculumID == curriculumID {
                return [KnowledgeNode(point: node.point, children: children)]
            }
            return children
        }
    }

    /// 设置页：某学科下可选版本（已弃用的仅在当前已选时保留），按 sort_order / id 排序
    public static func selectable(_ curricula: [Curriculum], subjectID: Int, selectedID: Int?,
                                  stage: CurriculumStage = .all, grade: Int? = nil) -> [Curriculum] {
        curricula
            .filter { $0.subjectID == subjectID && (!$0.deprecated || $0.id == selectedID)
                && ((stage.matches($0) && $0.includesGrade(grade)) || $0.id == selectedID) }
            .sorted { ($0.sortOrder ?? .max, $0.id) < ($1.sortOrder ?? .max, $1.id) }
    }
}
