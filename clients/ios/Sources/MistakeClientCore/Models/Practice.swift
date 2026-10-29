import Foundation

/// 练习套卷（openapi.yaml: PracticeSet）。
/// 服务端生成、仅下行；「创建套卷」是即时 REST 调用而非同步行为（SYNC_PROTOCOL.md §7）。
public struct PracticeSet: Codable, Identifiable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
        case manual = "MANUAL"
        case kp = "KP"
        case smart = "SMART"
    }

    public enum Status: String, Codable, Sendable {
        case generating = "GENERATING"
        case ready = "READY"
        case inProgress = "IN_PROGRESS"
        case finished = "FINISHED"

        /// 轮询终止态：首次 GET 答题视图会使 READY→IN_PROGRESS（openapi.yaml /practice/sets/{id}），
        /// 两者都表示题目已就绪可进入答题。
        public var isAnswerable: Bool {
            self == .ready || self == .inProgress
        }
    }

    public var id: UUID
    public var title: String?
    public var source: Source?
    public var subjectID: Int?
    public var status: Status?
    public var totalCount: Int?
    /// 计时模式秒数，nil = 不限时
    public var timeLimitS: Int?
    public var score: Double?
    public var createdAt: Date?
    public var finishedAt: Date?

    public init(
        id: UUID,
        title: String? = nil,
        source: Source? = nil,
        subjectID: Int? = nil,
        status: Status? = nil,
        totalCount: Int? = nil,
        timeLimitS: Int? = nil,
        score: Double? = nil,
        createdAt: Date? = nil,
        finishedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.source = source
        self.subjectID = subjectID
        self.status = status
        self.totalCount = totalCount
        self.timeLimitS = timeLimitS
        self.score = score
        self.createdAt = createdAt
        self.finishedAt = finishedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, title, source, status, score
        case subjectID = "subject_id"
        case totalCount = "total_count"
        case timeLimitS = "time_limit_s"
        case createdAt = "created_at"
        case finishedAt = "finished_at"
    }
}

/// AI 生成的变式题（openapi.yaml: GeneratedProblem）。仅下行。
public struct GeneratedProblem: Codable, Identifiable, Hashable, Sendable {
    public enum VerifyMethod: String, Codable, Sendable {
        case crossModel = "CROSS_MODEL"
        case none = "NONE"
    }

    public var id: UUID
    public var mistakeID: UUID?
    public var content: MistakeContent?
    public var confidenceScore: Double?
    public var verifyMethod: VerifyMethod?
    /// 恒定 true，客户端据此展示「AI 生成」标识
    public var aiGenerated: Bool?
    public var createdAt: Date?

    public init(
        id: UUID,
        mistakeID: UUID? = nil,
        content: MistakeContent? = nil,
        confidenceScore: Double? = nil,
        verifyMethod: VerifyMethod? = nil,
        aiGenerated: Bool? = true,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.mistakeID = mistakeID
        self.content = content
        self.confidenceScore = confidenceScore
        self.verifyMethod = verifyMethod
        self.aiGenerated = aiGenerated
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, content
        case mistakeID = "mistake_id"
        case confidenceScore = "confidence_score"
        case verifyMethod = "verify_method"
        case aiGenerated = "ai_generated"
        case createdAt = "created_at"
    }
}

/// 答题视图（openapi.yaml: PracticeItemView）——判分前不含答案/解析。
public struct PracticeItemView: Codable, Identifiable, Hashable, Sendable {
    public struct Problem: Codable, Hashable, Sendable {
        public var id: UUID
        public var stemText: String?
        public var stemLatex: String?
        public var images: [String]?
        public var options: [MistakeContent.Option]?

        public init(
            id: UUID,
            stemText: String? = nil,
            stemLatex: String? = nil,
            images: [String]? = nil,
            options: [MistakeContent.Option]? = nil
        ) {
            self.id = id
            self.stemText = stemText
            self.stemLatex = stemLatex
            self.images = images
            self.options = options
        }

        enum CodingKeys: String, CodingKey {
            case id, images, options
            case stemText = "stem_text"
            case stemLatex = "stem_latex"
        }
    }

    public var itemID: UUID
    public var seq: Int?
    public var problem: Problem?

    public var id: UUID { itemID }

    public init(itemID: UUID, seq: Int? = nil, problem: Problem? = nil) {
        self.itemID = itemID
        self.seq = seq
        self.problem = problem
    }

    enum CodingKeys: String, CodingKey {
        case itemID = "item_id"
        case seq, problem
    }
}

/// 创建套卷受理回执（POST /practice/sets → 202）。
public struct CreatePracticeSetResult: Codable, Hashable, Sendable {
    public var setID: UUID
    public var status: PracticeSet.Status?

    public init(setID: UUID, status: PracticeSet.Status? = nil) {
        self.setID = setID
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case setID = "set_id"
        case status
    }
}

/// 套卷历史分页（GET /practice/sets；CursorPage: next_cursor + has_more）。
public struct PracticeSetPage: Codable, Sendable {
    public var items: [PracticeSet]
    public var nextCursor: String?
    public var hasMore: Bool?

    public init(items: [PracticeSet], nextCursor: String? = nil, hasMore: Bool? = nil) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }

    enum CodingKeys: String, CodingKey {
        case items
        case nextCursor = "next_cursor"
        case hasMore = "has_more"
    }
}

/// 套卷答题视图（GET /practice/sets/{id}）。READY/IN_PROGRESS 下题目不含答案/解析。
public struct PracticeSetDetail: Codable, Sendable {
    public var set: PracticeSet
    public var items: [PracticeItemView]

    public init(set: PracticeSet, items: [PracticeItemView]) {
        self.set = set
        self.items = items
    }
}

/// 交卷判分概况（POST /practice/sets/{id}/answers → 200）。
/// 客观题即时判分（graded_auto）；主观题进 LLM 判分队列（pending_llm），结果经 sync 下行。
public struct PracticeSubmitResult: Codable, Hashable, Sendable {
    public var gradedAuto: Int?
    public var pendingLLM: Int?
    public var preliminaryScore: Double?

    public init(gradedAuto: Int? = nil, pendingLLM: Int? = nil, preliminaryScore: Double? = nil) {
        self.gradedAuto = gradedAuto
        self.pendingLLM = pendingLLM
        self.preliminaryScore = preliminaryScore
    }

    enum CodingKeys: String, CodingKey {
        case gradedAuto = "graded_auto"
        case pendingLLM = "pending_llm"
        case preliminaryScore = "preliminary_score"
    }
}

/// 成绩明细条目（GET /practice/sets/{id}/result: PracticeResultItem）。
/// 判分后 problem 含完整解答（answer/analysis）。
public struct PracticeResultItem: Codable, Identifiable, Hashable, Sendable {
    public enum GradedBy: String, Codable, Sendable {
        case auto = "AUTO"
        case llm = "LLM"
    }

    public var itemID: UUID
    public var seq: Int?
    public var problem: GeneratedProblem?
    public var userAnswer: String?
    /// nil = LLM 判分中（openapi.yaml: is_correct nullable）
    public var isCorrect: Bool?
    public var gradedBy: GradedBy?
    public var gradingComment: String?
    public var durationMS: Int?
    /// 源头错题（错因对比用）
    public var sourceMistakeID: UUID?
    /// 得分比例 0..1；nil = 待判分或旧服务端（回退 isCorrect）
    public var scoreRatio: Double?
    /// 得分点明细（仅 FINISHED 套题中的部分得分题）
    public var rubric: [RubricPoint]?

    public var id: UUID { itemID }

    public enum Verdict: Equatable, Sendable { case correct, partial, incorrect, pending }

    /// 对/部分正确/错/判分中；无 score_ratio 时按 isCorrect 回退
    public var verdict: Verdict {
        if let ratio = scoreRatio {
            if ratio >= 0.999 { return .correct }
            return ratio > 0 ? .partial : .incorrect
        }
        switch isCorrect {
        case .some(true): return .correct
        case .some(false): return .incorrect
        case .none: return .pending
        }
    }

    public var scorePercentText: String? {
        guard let ratio = scoreRatio else { return nil }
        return "\(Int((min(max(ratio, 0), 1) * 100).rounded()))%"
    }

    public var verdictAccessibilityText: String {
        switch verdict {
        case .correct: return "回答正确"
        case .incorrect: return "回答错误"
        case .pending: return "判分中"
        case .partial: return "部分正确，得分 \(scorePercentText ?? "")"
        }
    }

    public func visibleGradingComment(finished: Bool) -> String? {
        guard finished, isCorrect != nil, let gradingComment,
              !gradingComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return gradingComment
    }

    public init(
        itemID: UUID,
        seq: Int? = nil,
        problem: GeneratedProblem? = nil,
        userAnswer: String? = nil,
        isCorrect: Bool? = nil,
        gradedBy: GradedBy? = nil,
        gradingComment: String? = nil,
        durationMS: Int? = nil,
        sourceMistakeID: UUID? = nil,
        scoreRatio: Double? = nil,
        rubric: [RubricPoint]? = nil
    ) {
        self.scoreRatio = scoreRatio
        self.rubric = rubric
        self.itemID = itemID
        self.seq = seq
        self.problem = problem
        self.userAnswer = userAnswer
        self.isCorrect = isCorrect
        self.gradedBy = gradedBy
        self.gradingComment = gradingComment
        self.durationMS = durationMS
        self.sourceMistakeID = sourceMistakeID
    }

    enum CodingKeys: String, CodingKey {
        case itemID = "item_id"
        case seq, problem
        case userAnswer = "user_answer"
        case isCorrect = "is_correct"
        case gradedBy = "graded_by"
        case gradingComment = "grading_comment"
        case durationMS = "duration_ms"
        case sourceMistakeID = "source_mistake_id"
        case scoreRatio = "score_ratio"
        case rubric
    }
}

/// 部分得分题的得分点
public struct RubricPoint: Codable, Hashable, Sendable {
    public var point: String
    public var awarded: Bool
    public var reason: String?

    public init(point: String, awarded: Bool, reason: String? = nil) {
        self.point = point
        self.awarded = awarded
        self.reason = reason
    }
}

/// 题目举报（POST /practice/problems/{id}/report → 204）。
public struct PracticeProblemReport: Codable, Hashable, Sendable {
    public enum Category: String, Codable, CaseIterable, Hashable, Sendable {
        case wrongAnswer = "WRONG_ANSWER"
        case badStem = "BAD_STEM"
        case duplicate = "DUPLICATE"
        case other = "OTHER"
    }

    public var reason: String
    public var categories: [Category]

    public init(reason: String = "", categories: [Category] = [.other]) {
        self.reason = reason
        self.categories = categories
    }
}

/// 成绩单（GET /practice/sets/{id}/result）。
public struct PracticeResult: Codable, Sendable {
    public var set: PracticeSet
    public var items: [PracticeResultItem]
    /// 已得分（未判分时缺省）
    public var earned: Double?
    public var total: Int?

    public init(set: PracticeSet, items: [PracticeResultItem], earned: Double? = nil, total: Int? = nil) {
        self.set = set
        self.items = items
        self.earned = earned
        self.total = total
    }

    /// 「得分 3.5 / 5」；任一缺省返回 nil（回退旧的整套 score 展示）
    public var earnedText: String? {
        guard let earned, let total else { return nil }
        let e = earned.rounded() == earned ? String(Int(earned)) : String(format: "%.1f", earned)
        return "\(e) / \(total)"
    }
}
