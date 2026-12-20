import Foundation

/// 通知类别（GET/PUT /notifications/preferences 的 categories 白名单）。
public enum NotificationCategory: String, CaseIterable, Codable, Sendable {
    case review
    case assignment
    case system

    public var title: String {
        switch self {
        case .review: return "复习提醒"
        case .assignment: return "作业通知"
        case .system: return "系统通知"
        }
    }

    public var detail: String {
        switch self {
        case .review: return "到期复习的提醒；免打扰期间会延后到免打扰结束后发送"
        case .assignment: return "新作业、临近截止、催交等；免打扰期间会延后到免打扰结束后发送"
        case .system: return "账号与服务公告；免打扰期间的系统通知会被丢弃，不会补发"
        }
    }
}

/// 免打扰时段：三项必须齐全且 start ≠ end；start > end 表示跨午夜（如 22:00–07:00）。
public struct QuietHours: Codable, Hashable, Sendable {
    public var start: String
    public var end: String
    public var timezone: String

    public init(start: String = "22:00", end: String = "07:00", timezone: String = QuietHours.deviceTimezone) {
        self.start = start
        self.end = end
        self.timezone = timezone
    }

    /// 设备时区的 IANA 标识（如 Asia/Shanghai）
    public static var deviceTimezone: String { TimeZone.current.identifier }

    /// "HH:MM"（00:00–23:59）→ 当日分钟数；非法返回 nil
    public static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }

    public static func format(minutes: Int) -> String {
        let m = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    public var startMinutes: Int? { Self.minutes(start) }
    public var endMinutes: Int? { Self.minutes(end) }

    /// 跨午夜（结束时间在次日）
    public var crossesMidnight: Bool {
        guard let s = startMinutes, let e = endMinutes else { return false }
        return s > e
    }

    public enum ValidationError: Error, Equatable, Sendable {
        case invalidTime
        case invalidTimezone
        case invalidQuietHours
    }

    /// 本地校验，与服务端 INVALID_QUIET_TIME / INVALID_TIMEZONE / INVALID_QUIET_HOURS 对齐
    public func validate() -> ValidationError? {
        guard let s = startMinutes, let e = endMinutes else { return .invalidTime }
        if TimeZone(identifier: timezone) == nil || timezone.isEmpty { return .invalidTimezone }
        if s == e { return .invalidQuietHours }
        return nil
    }
}

/// 通知偏好。未保存过 = 默认全开、无免打扰。
public struct NotificationPreferences: Codable, Hashable, Sendable {
    public var review: Bool
    public var assignment: Bool
    public var system: Bool
    public var quietHours: QuietHours?
    public var updatedAt: Date?

    public init(review: Bool = true, assignment: Bool = true, system: Bool = true,
                quietHours: QuietHours? = nil, updatedAt: Date? = nil) {
        self.review = review
        self.assignment = assignment
        self.system = system
        self.quietHours = quietHours
        self.updatedAt = updatedAt
    }

    public subscript(category: NotificationCategory) -> Bool {
        get {
            switch category {
            case .review: return review
            case .assignment: return assignment
            case .system: return system
            }
        }
        set {
            switch category {
            case .review: review = newValue
            case .assignment: assignment = newValue
            case .system: system = newValue
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case categories
        case quietHours = "quiet_hours"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 缺失的类别按默认（开）处理
        let categories = (try? c.decodeIfPresent([String: Bool].self, forKey: .categories)) ?? [:]
        review = categories["review"] ?? true
        assignment = categories["assignment"] ?? true
        system = categories["system"] ?? true
        quietHours = try? c.decodeIfPresent(QuietHours.self, forKey: .quietHours)
        updatedAt = try? c.decodeIfPresent(Date.self, forKey: .updatedAt)
    }

    /// PUT 整体替换：三类别齐全；quiet_hours 取消时显式 null
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(["review": review, "assignment": assignment, "system": system], forKey: .categories)
        if let quietHours {
            try c.encode(quietHours, forKey: .quietHours)
        } else {
            try c.encodeNil(forKey: .quietHours)
        }
    }
}

/// 通知偏好错误码 → 中文文案
public enum NotificationErrorMessages {
    static let codeMessages: [String: String] = [
        "INVALID_NOTIFICATION_CATEGORY": "包含不支持的通知类别，请升级应用后重试",
        "INVALID_CATEGORY_VALUE": "通知开关的值不合法，请重试",
        "INVALID_QUIET_TIME": "免打扰时间格式不正确，请重新选择",
        "INVALID_QUIET_HOURS": "免打扰需同时设置开始、结束时间和时区，且开始与结束时间不能相同",
        "INVALID_TIMEZONE": "时区无效，请重新选择",
    ]

    public static func message(for error: Error) -> String {
        if let api = error as? APIClient.APIError {
            switch api {
            case .badRequest(let code, let serverMessage):
                if let code, let text = codeMessages[code] { return text }
                return serverMessage.flatMap { $0.isEmpty ? nil : $0 } ?? "提交的内容不合法，请检查后重试"
            case .unauthorized: return "登录已失效，请重新登录"
            case .transport: return "网络不可用，通知设置需要联网"
            case .serverError: return "服务暂时不可用，请稍后重试"
            case .rateLimited: return "操作过于频繁，请稍后再试"
            default: break
            }
        }
        if let validation = error as? QuietHours.ValidationError { return message(for: validation) }
        return error.localizedDescription
    }

    public static func message(for validation: QuietHours.ValidationError) -> String {
        switch validation {
        case .invalidTime: return codeMessages["INVALID_QUIET_TIME"]!
        case .invalidTimezone: return codeMessages["INVALID_TIMEZONE"]!
        case .invalidQuietHours: return codeMessages["INVALID_QUIET_HOURS"]!
        }
    }
}

extension APIClient {
    public func getNotificationPreferences() async throws -> NotificationPreferences {
        try await request(path: "/notifications/preferences", method: "GET",
                          body: nil as Empty?, authorized: true)
    }

    /// 整体替换（缺失类别重置为开；quietHours=nil 取消免打扰）
    public func putNotificationPreferences(_ prefs: NotificationPreferences) async throws -> NotificationPreferences {
        try await request(path: "/notifications/preferences", method: "PUT",
                          body: prefs, authorized: true, retryTransientFailures: false)
    }
}
