import Foundation

/// 同步域（SYNC_PROTOCOL.md §2）。每个域独立游标、独立 push/pull，可并行。
public enum SyncScope: String, Codable, Sendable, CaseIterable {
    /// mistakes、tags、mistake_kps、mistake_tags（双向，mistake-svc）
    case userData = "user_data"
    /// review_plans（下行为主）、review_logs（上行 append-only）
    case reviewData = "review_data"
    /// generated_problems / practice_sets / items（下行）、practice_attempts（上行）
    case practiceData = "practice_data"
    /// subjects、knowledge_points、knowledge_edges（仅下行，全局共享）
    case catalog
}

/// 上行 mutation 操作类型（SYNC_PROTOCOL.md §4.1）。
public enum MutationOp: String, Codable, Sendable {
    case create, update, delete
}

/// 上行变更条目（SYNC_PROTOCOL.md §4.1）。
/// - mutationID：客户端生成的幂等键（UUID v4），重试必须复用同一 ID
/// - baseSeq：客户端已知的该实体最大 sync_seq；新实体为 0
/// - payload：全量实体字段（非字段级 diff）
public struct Mutation: Codable, Identifiable, Hashable, Sendable {
    public var mutationID: UUID
    public var entityType: String
    public var entityID: UUID
    public var op: MutationOp
    public var baseSeq: Int64
    public var clientUpdatedAt: Date
    public var payload: JSONValue?

    public var id: UUID { mutationID }

    public init(
        mutationID: UUID = UUID(),
        entityType: String,
        entityID: UUID,
        op: MutationOp,
        baseSeq: Int64 = 0,
        clientUpdatedAt: Date = Date(),
        payload: JSONValue? = nil
    ) {
        self.mutationID = mutationID
        self.entityType = entityType
        self.entityID = entityID
        self.op = op
        self.baseSeq = baseSeq
        self.clientUpdatedAt = clientUpdatedAt
        self.payload = payload
    }

    enum CodingKeys: String, CodingKey {
        case mutationID = "mutation_id"
        case entityType = "entity_type"
        case entityID = "entity_id"
        case op
        case baseSeq = "base_seq"
        case clientUpdatedAt = "client_updated_at"
        case payload
    }
}

/// push 单批上限（SYNC_PROTOCOL.md §4.1，硬上限 200 条）。
public let syncPushBatchLimit = 200

/// pull 单页上限（SYNC_PROTOCOL.md §5.2，硬上限 500 条）。
public let syncPullPageLimit = 500

// MARK: - Push 响应（逐条裁决，SYNC_PROTOCOL.md §4.2）

public enum MutationStatus: String, Codable, Sendable {
    /// 已应用 → 本地标记 SYNCED，记录 sync_seq
    case applied
    /// mutation_id 幂等命中 → 同 applied
    case duplicate
    /// 与服务器版本冲突 → 按 §6.3 处理（快照 + server_version 覆盖本地）
    case conflict
    /// 校验失败等 → 标记 FAILED 进死信，不阻塞后续
    case error
}

public struct MutationResult: Codable, Hashable, Sendable {
    public var mutationID: UUID
    public var status: MutationStatus
    public var entityID: UUID?
    public var syncSeq: Int64?
    /// status=conflict 时返回的服务端当前完整实体
    public var serverVersion: JSONValue?
    /// status=error 时返回的错误码（如 VALIDATION_FAILED）
    public var code: String?
    public var message: String?

    public init(
        mutationID: UUID,
        status: MutationStatus,
        entityID: UUID? = nil,
        syncSeq: Int64? = nil,
        serverVersion: JSONValue? = nil,
        code: String? = nil,
        message: String? = nil
    ) {
        self.mutationID = mutationID
        self.status = status
        self.entityID = entityID
        self.syncSeq = syncSeq
        self.serverVersion = serverVersion
        self.code = code
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case mutationID = "mutation_id"
        case status
        case entityID = "entity_id"
        case syncSeq = "sync_seq"
        case serverVersion = "server_version"
        case code, message
    }
}

public struct PushBatchResult: Codable, Sendable {
    public var scope: SyncScope
    public var results: [MutationResult]
    public var serverTime: Date?

    public init(scope: SyncScope, results: [MutationResult], serverTime: Date? = nil) {
        self.scope = scope
        self.results = results
        self.serverTime = serverTime
    }

    enum CodingKeys: String, CodingKey {
        case scope, results
        case serverTime = "server_time"
    }
}

// MARK: - Pull 响应（SYNC_PROTOCOL.md §5.2）

public enum PullOp: String, Codable, Sendable {
    case upsert, delete
}

/// 下行变更条目。变更与 tombstone 已合入同一序列（§5.2）：
/// 软删除实体以 op=delete 出现在序列里，客户端无需单独拉 tombstone 表。
/// 未知 entity_type 客户端忽略并继续，游标照常前进（§10）。
///
/// 实体 id 双表示（对齐 Android SqlDelight：各业务表 id 列均为 TEXT）：
/// - `entityID`：客户端可写实体的 UUID（§3.1）；catalog 实体 id 是整数时为 nil
/// - `entityIDText`：落库用的原始 id 文本（catalog 三表 id 是 SMALLINT/BIGINT，
///   按 TEXT 存储，不要硬转 UUID 否则下行变更会被静默丢弃）
/// 解码 entity_id 为宽松模式（§10）：UUID 字符串 / 数字字符串 / JSON 整数都接受。
public struct PullChange: Codable, Hashable, Sendable {
    public var syncSeq: Int64
    public var entityType: String
    public var entityID: UUID?
    public var entityIDText: String
    public var op: PullOp
    public var updatedAt: Date?
    /// op=delete 时缺省
    public var payload: JSONValue?

    public init(
        syncSeq: Int64,
        entityType: String,
        entityID: UUID,
        op: PullOp,
        updatedAt: Date? = nil,
        payload: JSONValue? = nil
    ) {
        self.syncSeq = syncSeq
        self.entityType = entityType
        self.entityID = entityID
        self.entityIDText = entityID.uuidString.lowercased()
        self.op = op
        self.updatedAt = updatedAt
        self.payload = payload
    }

    /// catalog 域整数 id 构造入口（knowledge_point / knowledge_edge 为 BIGINT，subject 为 SMALLINT，§7）
    public init(
        syncSeq: Int64,
        entityType: String,
        entityIDText: String,
        op: PullOp,
        updatedAt: Date? = nil,
        payload: JSONValue? = nil
    ) {
        self.syncSeq = syncSeq
        self.entityType = entityType
        self.entityID = UUID(uuidString: entityIDText)
        self.entityIDText = entityIDText
        self.op = op
        self.updatedAt = updatedAt
        self.payload = payload
    }

    enum CodingKeys: String, CodingKey {
        case syncSeq = "sync_seq"
        case entityType = "entity_type"
        case entityID = "entity_id"
        case op
        case updatedAt = "updated_at"
        case payload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        syncSeq = try container.decode(Int64.self, forKey: .syncSeq)
        entityType = try container.decode(String.self, forKey: .entityType)
        // entity_id 宽松解码：catalog 实体下发的是整数 id
        let text: String
        if let string = try? container.decode(String.self, forKey: .entityID) {
            text = string
        } else if let int = try? container.decode(Int64.self, forKey: .entityID) {
            text = String(int)
        } else {
            throw DecodingError.dataCorruptedError(
                forKey: .entityID, in: container,
                debugDescription: "entity_id 既非字符串也非整数"
            )
        }
        entityIDText = text
        entityID = UUID(uuidString: text)
        op = try container.decode(PullOp.self, forKey: .op)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        payload = try container.decodeIfPresent(JSONValue.self, forKey: .payload)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(syncSeq, forKey: .syncSeq)
        try container.encode(entityType, forKey: .entityType)
        // entity_id 以原始文本输出，编解码往返不丢 catalog 整数 id
        try container.encode(entityIDText, forKey: .entityID)
        try container.encode(op, forKey: .op)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(payload, forKey: .payload)
    }
}

public struct PullPage: Codable, Sendable {
    public var scope: SyncScope
    public var changes: [PullChange]
    public var nextCursor: Int64
    /// true 时客户端立即用 next_cursor 续拉
    public var hasMore: Bool
    public var serverTime: Date?

    public init(
        scope: SyncScope,
        changes: [PullChange],
        nextCursor: Int64,
        hasMore: Bool,
        serverTime: Date? = nil
    ) {
        self.scope = scope
        self.changes = changes
        self.nextCursor = nextCursor
        self.hasMore = hasMore
        self.serverTime = serverTime
    }

    enum CodingKeys: String, CodingKey {
        case scope, changes
        case nextCursor = "next_cursor"
        case hasMore = "has_more"
        case serverTime = "server_time"
    }
}

/// 本地记录的同步状态（SYNC_PROTOCOL.md §9.2）。
public enum LocalSyncStatus: String, Codable, Sendable {
    case synced = "SYNCED"
    case pending = "PENDING"
    case failed = "FAILED"
}

/// 冲突时本地被覆盖版本的快照（local_snapshots 表，保留 7 天，§6.3）。
/// 详情页「历史版本」只读展示：快照时间 + 题干摘要 + 覆盖它的服务端 sync_seq。
public struct LocalSnapshot: Identifiable, Hashable, Sendable {
    /// local_snapshots 自增主键
    public var id: Int64
    public var entityType: String
    /// 实体 id 原始文本（同 PullChange.entityIDText）
    public var entityID: String
    /// 被覆盖的本地版本全量 payload
    public var payload: JSONValue
    /// 覆盖它的服务端 sync_seq
    public var overwrittenBySeq: Int64
    /// 快照写入时间（冲突解决时刻）
    public var createdAt: Date

    public init(
        id: Int64,
        entityType: String,
        entityID: String,
        payload: JSONValue,
        overwrittenBySeq: Int64,
        createdAt: Date
    ) {
        self.id = id
        self.entityType = entityType
        self.entityID = entityID
        self.payload = payload
        self.overwrittenBySeq = overwrittenBySeq
        self.createdAt = createdAt
    }

    /// 题干摘要（错题 payload 的 content.stem_text；nil 表示图片题干未识别）
    public var stemSummary: String? {
        payload["content"]?["stem_text"]?.stringValue
    }
}

/// 死信条目（§9.2：push 返回 error → FAILED，UI 角标提示，支持手动重试/丢弃）。
/// 本地 mutations 表记为 status=DEAD；本结构是死信列表 UI 的展示模型。
public struct DeadMutation: Identifiable, Hashable, Sendable {
    public var mutationID: UUID
    public var scope: SyncScope
    public var entityType: String
    /// 实体 id 原始文本（同 PullChange.entityIDText：catalog 之外的可写实体都是 UUID）
    public var entityID: String
    public var op: MutationOp
    public var clientUpdatedAt: Date
    /// 服务端条目级 error 的 code/message（旧死信为 nil）
    public var errorCode: String?
    public var errorMessage: String?

    public var id: UUID { mutationID }

    /// 面向用户的失败原因（已知错误码给中文，未知回退服务端 message/码）
    public var reasonText: String? {
        TagRules.displayReason(code: errorCode, message: errorMessage)
    }

    public init(
        mutationID: UUID,
        scope: SyncScope,
        entityType: String,
        entityID: String,
        op: MutationOp,
        clientUpdatedAt: Date,
        errorCode: String? = nil,
        errorMessage: String? = nil
    ) {
        self.errorCode = errorCode
        self.errorMessage = errorMessage
        self.mutationID = mutationID
        self.scope = scope
        self.entityType = entityType
        self.entityID = entityID
        self.op = op
        self.clientUpdatedAt = clientUpdatedAt
    }
}
