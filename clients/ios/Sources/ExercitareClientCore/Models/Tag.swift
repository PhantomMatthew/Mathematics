import Foundation

/// 自由标签（user_data 同步域一等实体，SYNC_PROTOCOL.md §7）。
/// 服务端表 tags(id, user_id NULL=系统预置, name VARCHAR(30), type DEFAULT 'CAUSE',
/// sort_order)；上行 mutation payload 对齐 services/mistake 的 tagPayload
/// {name, type, sort_order}（create/update 同一结构，§4.1 全量字段语义）。
///
/// 编解码注意——下行 payload 是服务端 tags 行 JSON（PullTagChanges SELECT * 直接
/// marshal：{id, user_id, name, type, sort_order, created_at, updated_at, sync_seq}），
/// 系统预置的 user_id 为 null，自定义为真实 UUID；而本地新建尚未下行时 payload
/// 没有 user_id 键。isSystem 判定：本地写入带显式 is_system 键时优先；否则
/// user_id 键存在且为 null → 系统预置，键缺失（本地新建）→ 自定义。
public struct Tag: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    /// 名称（服务端 VARCHAR(30)，本地约束 1-30 字符）
    public var name: String
    /// 类型（如 "CAUSE" / "CUSTOM"；客户端当前只创建 CUSTOM，预置多为 CAUSE）
    public var type: String?
    public var sortOrder: Int
    /// 系统预置（user_id IS NULL）：只下行，客户端不可改/删（§7「系统预置标签只下行」）
    public var isSystem: Bool
    public var createdAt: Date?
    public var updatedAt: Date?
    /// 服务端 GET /tags 附带的引用计数（本地库不存；UI 以本地统计为准）
    public var mistakeCount: Int?

    public init(
        id: UUID = UUID(),
        name: String,
        type: String? = nil,
        sortOrder: Int = 0,
        isSystem: Bool = false,
        createdAt: Date? = nil,
        updatedAt: Date? = nil,
        mistakeCount: Int? = nil
    ) {
        self.mistakeCount = mistakeCount
        self.id = id
        self.name = name
        self.type = type
        self.sortOrder = sortOrder
        self.isSystem = isSystem
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, type
        case sortOrder = "sort_order"
        case userID = "user_id"
        case isSystem = "is_system"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case mistakeCount = "mistake_count"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mistakeCount = try? container.decodeIfPresent(Int.self, forKey: .mistakeCount)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        sortOrder = try container.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        if let system = try container.decodeIfPresent(Bool.self, forKey: .isSystem) {
            isSystem = system
        } else {
            // 下行 payload 无 is_system 键：user_id null → 系统预置；
            // 本地新建无 user_id 键 → 自定义（上行后经下行回写会带真实 user_id）
            let userID = try container.decodeIfPresent(UUID.self, forKey: .userID)
            isSystem = container.contains(.userID) && userID == nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(type, forKey: .type)
        try container.encode(sortOrder, forKey: .sortOrder)
        // 显式写 is_system：本地库（SSOT）读回时不再依赖 user_id 键是否存在
        try container.encode(isSystem, forKey: .isSystem)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }
}
