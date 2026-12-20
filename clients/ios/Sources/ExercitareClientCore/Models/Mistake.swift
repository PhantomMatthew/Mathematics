import Foundation

/// 错题内容 JSONB（openapi.yaml: MistakeContent）。
/// 字段全部可选——OCR 识别中/失败时内容可能不完整，协议要求宽松解码。
public struct MistakeContent: Codable, Hashable, Sendable {
    public struct Option: Codable, Hashable, Sendable {
        public var key: String?
        public var text: String?
        public init(key: String? = nil, text: String? = nil) {
            self.key = key
            self.text = text
        }
    }

    public struct CodeBlock: Codable, Hashable, Sendable {
        public var language: String?
        public var source: String?
        public var caption: String?
        public init(language: String? = nil, source: String? = nil, caption: String? = nil) {
            self.language = language
            self.source = source
            self.caption = caption
        }
    }

    public struct RubricItem: Codable, Hashable, Sendable {
        public var point: String?
        public var score: Double?
        public init(point: String? = nil, score: Double? = nil) {
            self.point = point
            self.score = score
        }
    }

    public var stemText: String?
    public var stemLatex: String?
    public var images: [String]?
    public var options: [Option]?
    /// 正确答案
    public var answer: String?
    /// 我的错误答案
    public var myAnswer: String?
    public var analysis: String?
    public var noteImages: [String]?
    public var codeBlocks: [CodeBlock]?
    public var answerType: String?
    public var partPromptText: String?
    public var partPromptLatex: String?
    public var rubric: [RubricItem]?
    public var mistakeMarks: [String]?
    public var questionCount: Int?
    public var questions: [MistakeContent]?
    public var llmIncorrect: Bool?
    public var incorrectReason: String?

    // 显式 wire 键（JSONCoding 约定：不做自动 snake 转换）
    enum CodingKeys: String, CodingKey {
        case stemText = "stem_text"
        case stemLatex = "stem_latex"
        case images, options, answer
        case myAnswer = "my_answer"
        case analysis
        case noteImages = "note_images"
        case codeBlocks = "code_blocks"
        case answerType = "answer_type"
        case partPromptText = "part_prompt_text"
        case partPromptLatex = "part_prompt_latex"
        case rubric
        case mistakeMarks = "mistake_marks"
        case questionCount = "question_count"
        case questions
        case llmIncorrect = "llm_incorrect"
        case incorrectReason = "incorrect_reason"
    }

    public init(
        stemText: String? = nil,
        stemLatex: String? = nil,
        images: [String]? = nil,
        options: [Option]? = nil,
        answer: String? = nil,
        myAnswer: String? = nil,
        analysis: String? = nil,
        noteImages: [String]? = nil,
        codeBlocks: [CodeBlock]? = nil,
        answerType: String? = nil,
        partPromptText: String? = nil,
        partPromptLatex: String? = nil,
        rubric: [RubricItem]? = nil,
        mistakeMarks: [String]? = nil,
        questionCount: Int? = nil,
        questions: [MistakeContent]? = nil,
        llmIncorrect: Bool? = nil,
        incorrectReason: String? = nil
    ) {
        self.stemText = stemText
        self.stemLatex = stemLatex
        self.images = images
        self.options = options
        self.answer = answer
        self.myAnswer = myAnswer
        self.analysis = analysis
        self.noteImages = noteImages
        self.codeBlocks = codeBlocks
        self.answerType = answerType
        self.partPromptText = partPromptText
        self.partPromptLatex = partPromptLatex
        self.rubric = rubric
        self.mistakeMarks = mistakeMarks
        self.questionCount = questionCount
        self.questions = questions
        self.llmIncorrect = llmIncorrect
        self.incorrectReason = incorrectReason
    }
}

/// OCR 识别状态（openapi.yaml: Mistake.ocr_status）。
public enum OCRStatus: String, Codable, Sendable {
    case none = "NONE"
    case recognizing = "RECOGNIZING"
    case done = "DONE"
    case failed = "FAILED"
}

/// 错题（openapi.yaml: Mistake）。
/// id 由客户端生成 UUID v4（SYNC_PROTOCOL.md §3.1），服务端不重新分配。
public struct Mistake: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var subjectID: Int
    public var content: MistakeContent
    public var mastery: Mastery?
    public var ocrStatus: OCRStatus?
    /// 来源（如「期中试卷」）
    public var source: String?
    /// 难度 1-5
    public var difficulty: Int?
    public var tagIDs: [UUID]?
    public var kpIDs: [Int64]?
    public var provenance: [String: JSONValue]?
    public var createdAt: Date?
    public var updatedAt: Date?
    /// 归档时间（nil = 未归档；旧服务端缺省）
    public var archivedAt: Date?

    public var isArchived: Bool { archivedAt != nil }

    public init(
        id: UUID = UUID(),
        subjectID: Int,
        content: MistakeContent = MistakeContent(),
        mastery: Mastery? = .unmastered,
        ocrStatus: OCRStatus? = OCRStatus.none,
        source: String? = nil,
        difficulty: Int? = nil,
        tagIDs: [UUID]? = nil,
        kpIDs: [Int64]? = nil,
        provenance: [String: JSONValue]? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        archivedAt: Date? = nil
    ) {
        self.archivedAt = archivedAt
        self.id = id
        self.subjectID = subjectID
        self.content = content
        self.mastery = mastery
        self.ocrStatus = ocrStatus
        self.source = source
        self.difficulty = difficulty
        self.tagIDs = tagIDs
        self.kpIDs = kpIDs
        self.provenance = provenance
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// 服务端下行 payload 由 protojson 生成，int64 数组（kp_ids）以字符串形式出现；
    /// 本地回写的 payload 是数字。两种都要能读，否则带知识点的错题整条被读路径丢弃。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        subjectID = try c.decode(Int.self, forKey: .subjectID)
        content = try c.decodeIfPresent(MistakeContent.self, forKey: .content) ?? MistakeContent()
        mastery = try c.decodeIfPresent(Mastery.self, forKey: .mastery)
        ocrStatus = try c.decodeIfPresent(OCRStatus.self, forKey: .ocrStatus)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        difficulty = try c.decodeIfPresent(Int.self, forKey: .difficulty)
        tagIDs = try c.decodeIfPresent([UUID].self, forKey: .tagIDs)
        if let numbers = try? c.decodeIfPresent([Int64].self, forKey: .kpIDs) {
            kpIDs = numbers
        } else if let texts = try c.decodeIfPresent([String].self, forKey: .kpIDs) {
            kpIDs = texts.compactMap { Int64($0) }
        }
        provenance = try c.decodeIfPresent([String: JSONValue].self, forKey: .provenance)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        archivedAt = try c.decodeIfPresent(Date.self, forKey: .archivedAt)
    }

    // convertFromSnakeCase 会把 subject_id → subjectId，与 subjectID 不匹配，
    // 故显式声明 CodingKeys 对齐 wire 格式。
    enum CodingKeys: String, CodingKey {
        case id
        case subjectID = "subject_id"
        case content
        case mastery
        case ocrStatus = "ocr_status"
        case source
        case difficulty
        case tagIDs = "tag_ids"
        case kpIDs = "kp_ids"
        case provenance
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case archivedAt = "archived_at"
    }
}

/// GET /mistakes?archived=exclude|only|include（缺省 exclude）
public enum ArchivedMode: String, CaseIterable, Hashable, Sendable {
    case exclude, only, include
}

/// 本地列表过滤，语义对齐 GET /mistakes：q（≤50 字符，按字面量大小写不敏感匹配）、
/// tag_ids（AND）、created_from/created_to（[from, to)）、archived。
public struct MistakeFilter: Hashable, Sendable {
    public static let maxQueryLength = 50
    public static let maxTagFilters = 10

    public var query: String
    public var subjectID: Int?
    public var knowledgePointID: Int64?
    public var tagID: UUID?
    public var tagIDs: [UUID]
    public var mastery: Mastery?
    public var archived: ArchivedMode
    public var createdFrom: Date?
    public var createdTo: Date?

    public init(query: String = "", subjectID: Int? = nil, knowledgePointID: Int64? = nil,
                tagID: UUID? = nil, mastery: Mastery? = nil, tagIDs: [UUID] = [],
                archived: ArchivedMode = .exclude, createdFrom: Date? = nil, createdTo: Date? = nil) {
        self.query = query
        self.subjectID = subjectID
        self.knowledgePointID = knowledgePointID
        self.tagID = tagID
        self.tagIDs = tagIDs
        self.mastery = mastery
        self.archived = archived
        self.createdFrom = createdFrom
        self.createdTo = createdTo
    }

    /// 无任何用户可见的筛选条件（归档缺省 exclude 不算筛选）
    public var isEmpty: Bool {
        normalizedQuery.isEmpty && subjectID == nil && knowledgePointID == nil && tagID == nil &&
            tagIDs.isEmpty && mastery == nil && archived == .exclude && createdFrom == nil && createdTo == nil
    }

    public var normalizedQuery: String {
        String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxQueryLength))
    }

    /// 生效的标签集合（tagID 与 tagIDs 取并集，AND 语义，≤10）
    public var requiredTagIDs: [UUID] {
        var all = tagIDs
        if let tagID, !all.contains(tagID) { all.append(tagID) }
        return Array(all.prefix(Self.maxTagFilters))
    }

    /// kpNames：知识点 id → 名称，用于 q 命中知识点名称
    public func matches(_ mistake: Mistake, kpNames: [Int64: String] = [:]) -> Bool {
        switch archived {
        case .exclude: if mistake.isArchived { return false }
        case .only: if !mistake.isArchived { return false }
        case .include: break
        }
        let query = normalizedQuery
        if !query.isEmpty {
            let kpText = (mistake.kpIDs ?? []).compactMap { kpNames[$0] }
            let haystacks = [mistake.content.stemText, mistake.content.analysis, mistake.content.myAnswer] + kpText.map(Optional.some)
            let hit = haystacks.contains { ($0 ?? "").range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            if !hit { return false }
        }
        if let subjectID, mistake.subjectID != subjectID { return false }
        if let knowledgePointID, !(mistake.kpIDs ?? []).contains(knowledgePointID) { return false }
        let tags = Set(mistake.tagIDs ?? [])
        if !requiredTagIDs.allSatisfy(tags.contains) { return false }
        if let mastery, mistake.mastery != mastery { return false }
        if createdFrom != nil || createdTo != nil {
            guard let created = mistake.createdAt else { return false }
            if let createdFrom, created < createdFrom { return false }
            if let createdTo, created >= createdTo { return false }
        }
        return true
    }

    public func apply(to mistakes: [Mistake], kpNames: [Int64: String] = [:]) -> [Mistake] {
        mistakes.filter { matches($0, kpNames: kpNames) }
    }
}
