import Foundation

/// 复习自评结果（三档，与 openapi.yaml /review/logs 的 grade 枚举一致）。
public enum Grade: String, Codable, Sendable, CaseIterable {
    case forgot = "FORGOT"
    case fuzzy = "FUZZY"
    case remembered = "REMEMBERED"
}

/// 掌握度状态机：UNMASTERED → REVIEWING → MASTERED，FORGOT 阶梯式回退。
public enum Mastery: String, Codable, Sendable {
    case unmastered = "UNMASTERED"
    case reviewing = "REVIEWING"
    case mastered = "MASTERED"
}
