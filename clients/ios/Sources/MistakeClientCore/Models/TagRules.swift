import Foundation

/// 标签规则与错误文案（服务端：≤50 个自定义标签/用户，名称 trim 后 1..20 字符、无控制字符、
/// 大小写不敏感唯一，每题 ≤10 个标签）。本地写入与服务端校验一致，离线也能给出同样提示。
public enum TagRules {
    public static let maxTagsPerUser = 50
    public static let maxNameLength = 20
    public static let maxTagsPerMistake = 10
    public static let maxBatchIDs = 100

    public enum Violation: String, Error, Equatable, Sendable {
        case nameInvalid = "TAG_NAME_INVALID"
        case nameDuplicate = "TAG_NAME_DUPLICATE"
        case limitExceeded = "TAG_LIMIT_EXCEEDED"
        case limitPerMistake = "TAG_LIMIT_PER_MISTAKE"
        case batchTooLarge = "BATCH_TOO_LARGE"
        case readonly = "TAG_READONLY"
        case notFound = "TAG_NOT_FOUND"
    }

    /// trim 后 1..20 字符且无控制字符；返回规范化名称，非法返回 nil
    public static func normalizedName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= maxNameLength,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return name
    }

    public static func isDuplicate(_ name: String, in existing: [String]) -> Bool {
        let key = name.lowercased()
        return existing.contains { $0.lowercased() == key }
    }

    /// 错误码 → 中文文案（REST 错误体与同步条目级 error 共用）
    public static let codeMessages: [String: String] = [
        "TAG_NAME_INVALID": "标签名需为 1–20 个字符，且不能包含控制字符",
        "VALIDATION_FAILED": "提交的内容不合法，请检查后重试",
        "TAG_READONLY": "系统预置标签不能修改或删除",
        "TAG_NOT_FOUND": "标签不存在或已被删除",
        "TAG_NAME_DUPLICATE": "已有同名标签（不区分大小写）",
        "TAG_LIMIT_EXCEEDED": "自定义标签已达上限（50 个），请先删除不用的标签",
        "TAG_LIMIT_PER_MISTAKE": "每道错题最多 10 个标签",
        "BATCH_TOO_LARGE": "一次最多操作 100 道错题",
    ]

    public static func message(forCode code: String?) -> String? {
        code.flatMap { codeMessages[$0] }
    }

    /// 同步死信/条目级 error 的展示文案：已知码给中文；未知回退服务端 message 或码本身
    public static func displayReason(code: String?, message: String?) -> String? {
        if let text = Self.message(forCode: code) { return text }
        if let message, !message.isEmpty { return message }
        return code
    }
}

extension TagRules.Violation: LocalizedError {
    public var errorDescription: String? { TagRules.codeMessages[rawValue] }
}
