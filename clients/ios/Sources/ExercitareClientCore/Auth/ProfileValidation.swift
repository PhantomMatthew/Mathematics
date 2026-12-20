import Foundation

/// 资料表单校验（openapi.yaml PATCH /users/me：nickname maxLength 50，grade 1-12）。
public enum ProfileValidation {
    public static let nicknameMaxLength = 50
    public static let gradeRange = 1...12

    /// 返回去空白后的昵称；为空或超长抛错。
    public static func validatedNickname(_ raw: String) throws -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw ProfileValidationError.emptyNickname }
        if text.count > nicknameMaxLength { throw ProfileValidationError.nicknameTooLong }
        return text
    }

    public static func validatedGrade(_ grade: Int) throws -> Int {
        guard gradeRange.contains(grade) else { throw ProfileValidationError.gradeOutOfRange }
        return grade
    }
}

public enum ProfileValidationError: Error, Equatable, LocalizedError {
    case emptyNickname
    case nicknameTooLong
    case gradeOutOfRange

    public var errorDescription: String? {
        switch self {
        case .emptyNickname: return "请输入昵称"
        case .nicknameTooLong: return "昵称不能超过 50 个字符"
        case .gradeOutOfRange: return "年级须为 1–12"
        }
    }
}
