import Foundation

/// 作业截止时间（绝对时间）校验：必须晚于当前；清除 = nil。
public enum AssignmentDue {
    public static let mustBeFutureMessage = "截止时间必须晚于当前时间"

    public static func validate(_ due: Date?, now: Date = Date()) -> String? {
        guard let due else { return nil }
        return due > now ? nil : mustBeFutureMessage
    }

    /// 旧的「N 小时后」换算：返回绝对截止时间（N ≥ 1）
    public static func date(hoursFromNow hours: Int, now: Date = Date()) -> Date? {
        hours >= 1 ? now.addingTimeInterval(Double(hours) * 3_600) : nil
    }
}

/// 标签旁的错题数：仅统计未归档、未删除的错题（后端 Tag.mistake_count 口径未约定，本地显示未归档数）。
public enum TagCounts {
    public static func unarchived(_ mistakes: [Mistake]) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for mistake in mistakes where !mistake.isArchived {
            for tag in Set(mistake.tagIDs ?? []) { counts[tag, default: 0] += 1 }
        }
        return counts
    }
}

/// 作业提醒偏移（截止前 N 小时推送 assignment.due_soon）校验与展示。
public enum ReminderOffsets {
    public static let maxCount = 3
    public static let range = 1...168
    public static let `default`: [Int] = [24]
    /// UI 可选的常用偏移（小时）
    public static let choices: [Int] = [1, 3, 6, 12, 24, 48, 72, 168]

    /// 规范化：去重、过滤非法值、升序、最多 3 个
    public static func normalized(_ offsets: [Int]) -> [Int] {
        Array(Set(offsets.filter { range.contains($0) }).sorted().prefix(maxCount))
    }

    public static func isValid(_ offsets: [Int]) -> Bool {
        offsets.count <= maxCount && offsets.allSatisfy { range.contains($0) } && Set(offsets).count == offsets.count
    }

    /// 服务端：未设 due_at 却设偏移会 400；返回应提交的值（无截止时间 → nil，不传该字段）
    public static func payload(_ offsets: [Int], dueAt: Date?) -> [Int]? {
        dueAt == nil ? nil : normalized(offsets)
    }

    public static func label(_ hours: Int) -> String {
        if hours % 24 == 0 { return "提前 \(hours / 24) 天" }
        return "提前 \(hours) 小时"
    }

    public static func summary(_ offsets: [Int]?) -> String {
        guard let offsets else { return "—" }
        return offsets.isEmpty ? "不提醒" : offsets.sorted(by: >).map(label).joined(separator: "、")
    }
}

/// PATCH /assignments/{id}：due_at 须为未来（null = 清除）；reminder_offsets_hours 可选。
public struct UpdateAssignmentRequest: Encodable, Sendable {
    public enum DueChange: Sendable, Equatable {
        case keep
        case clear
        case set(Date)
    }

    public var due: DueChange
    public var reminderOffsetsHours: [Int]?

    public init(due: DueChange = .keep, reminderOffsetsHours: [Int]? = nil) {
        self.due = due
        self.reminderOffsetsHours = reminderOffsetsHours
    }

    enum CodingKeys: String, CodingKey {
        case dueAt = "due_at"
        case reminderOffsetsHours = "reminder_offsets_hours"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch due {
        case .keep: break
        case .clear: try c.encodeNil(forKey: .dueAt)
        case .set(let date): try c.encode(date, forKey: .dueAt)
        }
        try c.encodeIfPresent(reminderOffsetsHours, forKey: .reminderOffsetsHours)
    }
}

/// POST /assignments/{id}/nudge 响应
public struct NudgeResult: Decodable, Equatable, Sendable {
    public var notified: Int

    public init(notified: Int) { self.notified = notified }

    public var message: String {
        notified > 0 ? "已提醒 \(notified) 位未完成的学生" : "没有未完成的学生"
    }
}

extension OrgErrorMessages {
    /// 「X 小时后可再次催交」；不足 1 小时按分钟，缺省给通用文案
    public static func nudgeCooldownMessage(retryAfterSeconds: Int?) -> String {
        guard let seconds = retryAfterSeconds, seconds > 0 else { return "催交过于频繁，请稍后再试" }
        if seconds >= 3_600 {
            return "\((seconds + 3_599) / 3_600) 小时后可再次催交"
        }
        return "\(max(1, (seconds + 59) / 60)) 分钟后可再次催交"
    }
}
