import Foundation

/// 导出任务类型（openapi.yaml /exports）。
/// WORKBOOK 错题本（含解答）；RETEST_PAPER 再测试卷（无答案，附答题区）。
public enum ExportType: String, Codable, Sendable, CaseIterable {
    case workbook = "WORKBOOK"
    case retestPaper = "RETEST_PAPER"
}

/// 导出任务状态（openapi.yaml: ExportJob.status）。
/// 创建后异步渲染：PENDING → RENDERING → DONE / FAILED。
public enum ExportStatus: String, Codable, Sendable {
    case pending = "PENDING"
    case rendering = "RENDERING"
    case done = "DONE"
    case failed = "FAILED"

    /// 终态（轮询停止条件）
    public var isTerminal: Bool { self == .done || self == .failed }
}

/// 导出任务（openapi.yaml: ExportJob）。
/// download_url 为对象存储预签名 GET（1 小时有效），免 Bearer 直接打开；
/// local dev 模式下可能是服务器本地文件路径（非 http），客户端显示路径文本而非打开。
public struct ExportJob: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var type: ExportType?
    public var status: ExportStatus?
    /// 预签名下载地址（DONE 时才有；local dev 可能是本地路径）
    public var downloadURL: String?
    public var pageCount: Int?
    public var createdAt: Date?

    public init(
        id: UUID,
        type: ExportType? = nil,
        status: ExportStatus? = nil,
        downloadURL: String? = nil,
        pageCount: Int? = nil,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.type = type
        self.status = status
        self.downloadURL = downloadURL
        self.pageCount = pageCount
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, type, status
        case downloadURL = "download_url"
        case pageCount = "page_count"
        case createdAt = "created_at"
    }
}

/// 导出筛选条件（openapi.yaml /exports filters，全部可选）。
/// date_from/date_to 为 date 格式字符串（yyyy-MM-dd）。
public struct ExportFilters: Codable, Hashable, Sendable {
    public var subjectID: Int?
    public var kpIDs: [Int64]?
    public var mastery: [String]?
    public var dateFrom: String?
    public var dateTo: String?

    public init(
        subjectID: Int? = nil,
        kpIDs: [Int64]? = nil,
        mastery: [String]? = nil,
        dateFrom: String? = nil,
        dateTo: String? = nil
    ) {
        self.subjectID = subjectID
        self.kpIDs = kpIDs
        self.mastery = mastery
        self.dateFrom = dateFrom
        self.dateTo = dateTo
    }

    enum CodingKeys: String, CodingKey {
        case subjectID = "subject_id"
        case kpIDs = "kp_ids"
        case mastery
        case dateFrom = "date_from"
        case dateTo = "date_to"
    }

    /// 是否全为空（空筛选等价于不带 filters，Live 层据此省略请求体字段）
    public var isEmpty: Bool {
        subjectID == nil && (kpIDs?.isEmpty ?? true) && (mastery?.isEmpty ?? true)
            && dateFrom == nil && dateTo == nil
    }

    /// openapi date 格式（yyyy-MM-dd）。固定 POSIX 公历防农历/佛历漂移；
    /// 时区默认本机——取「用户看到的日历日」而非 UTC 日
    public static func dayString(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

/// 导出选项（openapi.yaml /exports options）。
public struct ExportOptions: Codable, Hashable, Sendable {
    /// 是否附答案（默认 false）
    public var includeAnswers: Bool?
    /// 是否打乱题目顺序（默认 true）
    public var shuffle: Bool?
    /// 题目数量上限（1–500；nil 为所选范围内全部题目）
    public var questionLimit: Int?

    public init(includeAnswers: Bool? = nil, shuffle: Bool? = nil, questionLimit: Int? = nil) {
        self.includeAnswers = includeAnswers
        self.shuffle = shuffle
        self.questionLimit = questionLimit
    }

    enum CodingKeys: String, CodingKey {
        case includeAnswers = "include_answers"
        case shuffle
        case questionLimit = "question_limit"
    }
}

/// 创建导出任务的受理响应（202：export_id + status=PENDING）。
public struct CreateExportResult: Codable, Sendable {
    public var exportID: UUID
    public var status: ExportStatus?

    public init(exportID: UUID, status: ExportStatus? = nil) {
        self.exportID = exportID
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case exportID = "export_id"
        case status
    }
}

/// 导出历史分页（GET /exports；CursorPage: next_cursor + has_more）。
public struct ExportJobPage: Codable, Sendable {
    public var items: [ExportJob]
    public var nextCursor: String?
    public var hasMore: Bool?

    public init(items: [ExportJob], nextCursor: String? = nil, hasMore: Bool? = nil) {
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
