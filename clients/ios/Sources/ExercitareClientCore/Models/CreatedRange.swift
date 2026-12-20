import Foundation

/// 创建时间范围筛选：用户按「日」选择起止（含），转成 [from, to) 半开区间
/// （to = 结束日次日 00:00），与 GET /mistakes 的 created_from/created_to 同语义。
public enum CreatedRange {
    public static func bounds(
        fromDay: Date?, toDay: Date?, calendar: Calendar = .current
    ) -> (from: Date?, to: Date?) {
        let from = fromDay.map { calendar.startOfDay(for: $0) }
        let to = toDay.flatMap { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: $0)) }
        return (from, to)
    }

    /// 起始日晚于结束日时的提示（nil = 合法）
    public static func validationMessage(fromDay: Date?, toDay: Date?, calendar: Calendar = .current) -> String? {
        guard let fromDay, let toDay else { return nil }
        return calendar.startOfDay(for: fromDay) > calendar.startOfDay(for: toDay) ? "起始日期不能晚于结束日期" : nil
    }
}
