import Foundation

/// 全包统一的 JSON 编解码约定（ARCHITECTURE.md §4.6：传输 snake_case，端内转驼峰）。
///
/// 重要不变式：**所有线上模型必须显式声明 snake_case CodingKeys**，不得依赖
/// keyEncodingStrategy/keyDecodingStrategy 的自动转换——Darwin 的
/// convertFromSnakeCase 会把载荷键先转驼峰再匹配，显式 snake 键（如
/// "access_token"）反而永远匹配失败；convertToSnakeCase 则会把 "planID"
/// 转成 "plan_i_d"。显式键两种转换下都是恒等，最稳。
public enum JSONCoding {
    /// 解码器：时间戳兼容带/不带小数秒的 ISO8601；键匹配靠显式 CodingKeys。
    public static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = ISO8601.withFractional.date(from: text) ?? ISO8601.plain.date(from: text) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "无法解析 ISO8601 时间: \(text)"
            )
        }
        return d
    }

    /// 编码器：时间统一输出带小数秒的 ISO8601；键输出靠显式 CodingKeys。
    public static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(ISO8601.withFractional.string(from: date))
        }
        return e
    }
}

private enum ISO8601 {
    static let withFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}
