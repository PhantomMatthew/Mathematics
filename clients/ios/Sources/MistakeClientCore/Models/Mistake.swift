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

    // 显式 wire 键（JSONCoding 约定：不做自动 snake 转换）
    enum CodingKeys: String, CodingKey {
        case stemText = "stem_text"
        case stemLatex = "stem_latex"
        case images, options, answer
        case myAnswer = "my_answer"
        case analysis
        case noteImages = "note_images"
    }

    public init(
        stemText: String? = nil,
        stemLatex: String? = nil,
        images: [String]? = nil,
        options: [Option]? = nil,
        answer: String? = nil,
        myAnswer: String? = nil,
        analysis: String? = nil,
        noteImages: [String]? = nil
    ) {
        self.stemText = stemText
        self.stemLatex = stemLatex
        self.images = images
        self.options = options
        self.answer = answer
        self.myAnswer = myAnswer
        self.analysis = analysis
        self.noteImages = noteImages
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
    public var createdAt: Date?
    public var updatedAt: Date?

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
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.subjectID = subjectID
        self.content = content
        self.mastery = mastery
        self.ocrStatus = ocrStatus
        self.source = source
        self.difficulty = difficulty
        self.tagIDs = tagIDs
        self.kpIDs = kpIDs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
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
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct MistakeFilter: Hashable, Sendable {
    public var query: String
    public var subjectID: Int?
    public var knowledgePointID: Int64?
    public var tagID: UUID?
    public var mastery: Mastery?

    public init(query: String = "", subjectID: Int? = nil, knowledgePointID: Int64? = nil,
                tagID: UUID? = nil, mastery: Mastery? = nil) {
        self.query = query
        self.subjectID = subjectID
        self.knowledgePointID = knowledgePointID
        self.tagID = tagID
        self.mastery = mastery
    }

    public var isEmpty: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            subjectID == nil && knowledgePointID == nil && tagID == nil && mastery == nil
    }

    public func matches(_ mistake: Mistake) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty,
           !(mistake.content.stemText ?? "").localizedCaseInsensitiveContains(query),
           !(mistake.content.analysis ?? "").localizedCaseInsensitiveContains(query) {
            return false
        }
        if let subjectID, mistake.subjectID != subjectID { return false }
        if let knowledgePointID, !(mistake.kpIDs ?? []).contains(knowledgePointID) { return false }
        if let tagID, !(mistake.tagIDs ?? []).contains(tagID) { return false }
        if let mastery, mistake.mastery != mastery { return false }
        return true
    }

    public func apply(to mistakes: [Mistake]) -> [Mistake] {
        isEmpty ? mistakes : mistakes.filter(matches)
    }
}
