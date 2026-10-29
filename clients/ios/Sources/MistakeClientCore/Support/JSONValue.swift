import Foundation

/// 弱类型 JSON 值，用于同步报文中的 `payload` / `server_version` 等
/// 「完整实体但结构随实体类型变化」的字段（SYNC_PROTOCOL.md §4/§5）。
///
/// 协议要求两端 JSON 解码配置为宽松模式（§10：忽略未知字段），
/// 具体实体落库时由 LocalStore 实现方再映射为强类型模型。
public enum JSONValue: Codable, Hashable, Sendable {
    case string(String)
    case number(Double)
    case int(Int64)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .number(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let d): try container.encode(d)
        case .int(let i): try container.encode(i)
        case .bool(let b): try container.encode(b)
        case .null: try container.encodeNil()
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }

    /// 便捷下标：取 object 字段
    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }
}

extension JSONValue {
    /// 宽松取字符串（非 string 返回 nil）
    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    /// 宽松取浮点（int / number 都接受）
    public var doubleValue: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .number(let d): return d
        default: return nil
        }
    }

    /// 宽松取整数（int / number 都接受）
    public var intValue: Int64? {
        switch self {
        case .int(let i): return i
        case .number(let d): return Int64(d)
        default: return nil
        }
    }
}
