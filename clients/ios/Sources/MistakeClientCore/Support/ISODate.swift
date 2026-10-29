import Foundation

/// 端内统一的 ISO8601（UTC、带小数秒）文本编解码。
/// 用于 SQLite 日期列：TEXT 存储可按字典序直接排序/比较。
enum ISODate {
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func string(_ date: Date) -> String {
        formatter.string(from: date)
    }

    static func date(_ text: String) -> Date? {
        formatter.date(from: text)
    }
}
