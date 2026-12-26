import Foundation
import GRDB

/// GRDB 实现的 LocalStore（SQLite 是端内 SSOT，SYNC_PROTOCOL.md §1）。
///
/// schema 对齐同步域（§2）+ 端内同步元数据：
/// - 业务表：mistakes / tags / review_plans / review_logs / practice_sets / practice_attempts
///   （全量 payload 以 JSON TEXT 存储 + 少量索引列；SQLite 无 JSONB，
///   强类型映射由读路径 JSONCoding 完成）
/// - catalog 表（仅下行，§7）：subjects / curricula / knowledge_points / knowledge_edges / kp_mappings，
///   id 列 TEXT（catalog 实体 id 是整数，对齐 Android SqlDelight schema，见 catalog.sq）
/// - sync_state(scope, cursor, last_synced_at)：每域游标（§2）
/// - mutations：上行队列，status ∈ PENDING / SYNCED / DEAD
///   （DEAD 即 §9.2 的 FAILED 死信：UI 角标提示，支持手动重试/丢弃）
/// - local_snapshots：冲突时本地被覆盖版本快照，保留 7 天（§6.3）
///
/// 事务保证：applyChanges（整批变更 + 游标提交）与 resolveConflict
/// （快照 + 覆盖 + 队列标记）均在单个 dbQueue.write 内完成（§5.2/§6.3）。
public final class GRDBLocalStore: LocalStore, Sendable {

    public let dbQueue: DatabaseQueue

    public init(dbQueue: DatabaseQueue) throws {
        self.dbQueue = dbQueue
        try Self.migrator.migrate(dbQueue)
    }

    /// 生产库路径：Application Support/<bundle>/mistake.sqlite
    public static func defaultDatabaseURL(fileManager: FileManager = .default) throws -> URL {
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        let bundleID = Bundle.main.bundleIdentifier ?? "ExercitareClient"
        let dir = support.appendingPathComponent(bundleID, isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = dir.appendingPathComponent("mistake.sqlite")
        migrateLegacyDatabase(in: support, to: destination, fileManager: fileManager)
        return destination
    }

    static func migrateLegacyDatabase(in support: URL, to destination: URL, fileManager: FileManager = .default) {
        guard !fileManager.fileExists(atPath: destination.path) else { return }
        for bundleID in LegacyAppIdentity.bundleIdentifiers {
            let legacy = support.appendingPathComponent(bundleID, isDirectory: true).appendingPathComponent("mistake.sqlite")
            guard fileManager.fileExists(atPath: legacy.path) else { continue }
            for suffix in ["", "-wal", "-shm"] {
                let source = URL(fileURLWithPath: legacy.path + suffix)
                guard fileManager.fileExists(atPath: source.path) else { continue }
                try? fileManager.copyItem(at: source, to: URL(fileURLWithPath: destination.path + suffix))
            }
            return
        }
    }

    /// 生产库：Application Support/<bundle>/mistake.sqlite
    public static func makeDefault(fileManager: FileManager = .default) throws -> GRDBLocalStore {
        try GRDBLocalStore(dbQueue: DatabaseQueue(path: defaultDatabaseURL(fileManager: fileManager).path))
    }

    /// 生产库（含损坏自愈）：打不开视为库损坏，按 §8.3 路径删除库文件重建——
    /// 游标随新库归 0，下轮 sync 全量重拉。重建仍失败才抛错（真不可恢复）。
    public static func makeDefaultWithRecovery(fileManager: FileManager = .default) throws -> GRDBLocalStore {
        do {
            return try makeDefault(fileManager: fileManager)
        } catch {
            ClientLog.warning("本地库打不开（\(error.localizedDescription)），删库重建（§8.3）")
            if let url = try? defaultDatabaseURL(fileManager: fileManager) {
                // 主库 + WAL/SHM 一并删
                for suffix in ["", "-wal", "-shm"] {
                    try? fileManager.removeItem(at: URL(fileURLWithPath: url.path + suffix))
                }
            }
            return try makeDefault(fileManager: fileManager)
        }
    }

    /// 测试库：每个实例独立的内存数据库（真实跑 sqlite）。
    public static func makeInMemory() throws -> GRDBLocalStore {
        try GRDBLocalStore(dbQueue: DatabaseQueue())
    }

    // MARK: - schema（DatabaseMigrator，版本化演进）

    static let migrator: DatabaseMigrator = {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("syncSchemaV1") { db in
            try db.execute(sql: """
                CREATE TABLE sync_state (
                    scope TEXT PRIMARY KEY,
                    cursor INTEGER NOT NULL DEFAULT 0,
                    last_synced_at TEXT
                );
                CREATE TABLE mutations (
                    mutation_id TEXT PRIMARY KEY,
                    scope TEXT NOT NULL,
                    entity_type TEXT NOT NULL,
                    entity_id TEXT NOT NULL,
                    op TEXT NOT NULL,
                    base_seq INTEGER NOT NULL DEFAULT 0,
                    client_updated_at TEXT NOT NULL,
                    payload TEXT,
                    status TEXT NOT NULL DEFAULT 'PENDING'
                        CHECK(status IN ('PENDING','SYNCED','DEAD')),
                    sync_seq INTEGER
                );
                CREATE INDEX idx_mutations_scope_status
                    ON mutations(scope, status, client_updated_at);
                CREATE TABLE mistakes (
                    id TEXT PRIMARY KEY,
                    subject_id INTEGER,
                    payload TEXT NOT NULL,
                    sync_status TEXT NOT NULL DEFAULT 'SYNCED',
                    sync_seq INTEGER NOT NULL DEFAULT 0,
                    deleted INTEGER NOT NULL DEFAULT 0,
                    local_updated_at TEXT
                );
                CREATE INDEX idx_mistakes_subject ON mistakes(subject_id);
                CREATE TABLE review_plans (
                    id TEXT PRIMARY KEY,
                    mistake_id TEXT,
                    next_review_at TEXT,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX idx_review_plans_due ON review_plans(next_review_at);
                CREATE TABLE review_logs (
                    id TEXT PRIMARY KEY,
                    plan_id TEXT,
                    mistake_id TEXT,
                    payload TEXT NOT NULL,
                    sync_status TEXT NOT NULL DEFAULT 'SYNCED',
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX idx_review_logs_plan ON review_logs(plan_id);
                CREATE TABLE practice_sets (
                    id TEXT PRIMARY KEY,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE practice_attempts (
                    id TEXT PRIMARY KEY,
                    set_id TEXT,
                    payload TEXT NOT NULL,
                    sync_status TEXT NOT NULL DEFAULT 'SYNCED',
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE local_snapshots (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    entity_type TEXT NOT NULL,
                    entity_id TEXT NOT NULL,
                    payload TEXT NOT NULL,
                    overwritten_by_seq INTEGER NOT NULL,
                    created_at TEXT NOT NULL
                );
                CREATE INDEX idx_snapshots_entity ON local_snapshots(entity_type, entity_id);
                """)
        }
        // catalog 域（仅下行，§5.3/§7）：知识体系全局共享，游标是全局版本号。
        // id 列 TEXT——catalog 实体 id 是整数（subject SMALLINT / kp、edge BIGINT），
        // 对齐 Android SqlDelight catalog.sq；索引列从 payload JSON 提取。
        migrator.registerMigration("syncSchemaV2") { db in
            try db.execute(sql: """
                CREATE TABLE subjects (
                    id TEXT PRIMARY KEY,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE knowledge_points (
                    id TEXT PRIMARY KEY,
                    subject_id INTEGER,
                    parent_id INTEGER,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX idx_kp_subject ON knowledge_points(subject_id);
                CREATE INDEX idx_kp_parent ON knowledge_points(parent_id);
                CREATE TABLE knowledge_edges (
                    id TEXT PRIMARY KEY,
                    from_kp INTEGER,
                    to_kp INTEGER,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX idx_edges_from ON knowledge_edges(from_kp);
                """)
        }
        // v3：mistakes 增加 difficulty 索引列（录入/编辑的难度随 payload 维护，
        // payload JSON 仍是权威；存量行用 json_extract 回填，缺省为 NULL）。
        migrator.registerMigration("syncSchemaV3") { db in
            try db.execute(sql: """
                ALTER TABLE mistakes ADD COLUMN difficulty INTEGER;
                UPDATE mistakes SET difficulty = CAST(json_extract(payload, '$.difficulty') AS INTEGER);
                """)
        }
        // v4：tags 表（user_data 域一等实体，§7）——系统预置（user_id NULL）与
        // 用户自定义共用；列结构照 mistakes 风格：payload JSON TEXT 权威 +
        // name/sort_order 索引列（列表排序用）+ sync_status/sync_seq/local_updated_at。
        migrator.registerMigration("syncSchemaV4") { db in
            try db.execute(sql: """
                CREATE TABLE tags (
                    id TEXT PRIMARY KEY,
                    name TEXT,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    payload TEXT NOT NULL,
                    sync_status TEXT NOT NULL DEFAULT 'SYNCED',
                    sync_seq INTEGER NOT NULL DEFAULT 0,
                    local_updated_at TEXT
                );
                CREATE INDEX idx_tags_sort ON tags(sort_order, name);
                """)
        }
        migrator.registerMigration("syncSchemaV5") { db in
            try db.execute(sql: """
                ALTER TABLE review_plans ADD COLUMN sync_status TEXT NOT NULL DEFAULT 'SYNCED';
                ALTER TABLE practice_sets ADD COLUMN sync_status TEXT NOT NULL DEFAULT 'SYNCED';
                ALTER TABLE local_snapshots ADD COLUMN scope TEXT NOT NULL DEFAULT '';
                """)
        }
        // v6：catalog 增量——教材版本 curricula 与跨版本映射 kp_mappings（仅下行；
        // knowledge_points.curriculum_id 随 payload JSON 存放，读路径解码）。
        migrator.registerMigration("syncSchemaV6") { db in
            try db.execute(sql: """
                CREATE TABLE curricula (
                    id TEXT PRIMARY KEY,
                    subject_id INTEGER,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE kp_mappings (
                    id TEXT PRIMARY KEY,
                    from_kp INTEGER,
                    to_kp INTEGER,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX idx_kpmap_from ON kp_mappings(from_kp);
                CREATE INDEX idx_kpmap_to ON kp_mappings(to_kp);
                """)
        }
        // v7：practice_attempts.score_ratio（可空；旧行/旧服务端为 NULL，读路径回退 is_correct）
        migrator.registerMigration("syncSchemaV7") { db in
            try db.execute(sql: "ALTER TABLE practice_attempts ADD COLUMN score_ratio REAL")
            let rows = try Row.fetchAll(db, sql: "SELECT id, payload FROM practice_attempts")
            for row in rows {
                let text: String = row["payload"]
                guard let data = text.data(using: .utf8),
                      let payload = try? JSONDecoder().decode(JSONValue.self, from: data),
                      case .object(let obj) = payload,
                      let ratio = obj["score_ratio"]?.doubleValue else { continue }
                try db.execute(sql: "UPDATE practice_attempts SET score_ratio = ? WHERE id = ?",
                               arguments: [ratio, row["id"] as String])
            }
        }
        // v8：死信原因（服务端条目级 error 的 code/message，如 TAG_NAME_DUPLICATE）
        migrator.registerMigration("syncSchemaV8") { db in
            try db.execute(sql: "ALTER TABLE mutations ADD COLUMN error_code TEXT")
            try db.execute(sql: "ALTER TABLE mutations ADD COLUMN error_message TEXT")
        }
        migrator.registerMigration("syncSchemaV9") { db in
            try db.execute(sql: """
                CREATE TABLE competition_tracks (
                    id TEXT PRIMARY KEY,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE competition_nodes (
                    id TEXT PRIMARY KEY,
                    track_id INTEGER,
                    parent_id INTEGER,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX idx_competition_nodes_track ON competition_nodes(track_id);
                CREATE TABLE competition_edges (
                    id TEXT PRIMARY KEY,
                    from_kp INTEGER,
                    to_kp INTEGER,
                    payload TEXT NOT NULL,
                    sync_seq INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX idx_competition_edges_from ON competition_edges(from_kp);
                """)
        }
        return migrator
    }()

    /// 本地练习作答的得分比例；无记录或缺省返回 nil
    public func practiceAttemptScoreRatio(id: UUID) async throws -> Double? {
        try await dbQueue.read { db in
            try Double.fetchOne(db, sql: "SELECT score_ratio FROM practice_attempts WHERE id = ?",
                                arguments: [id.uuidString.lowercased()])
        }
    }

    /// entity_type → 本地表路由。协议中单复数都出现过（§4.1 用 "mistake"、
    /// §5.2 示例用 "review_plans"），两种都接受；未知类型按 §10 忽略。
    enum EntityTable: String, CaseIterable {
        case mistakes
        case tags
        case reviewPlans = "review_plans"
        case reviewLogs = "review_logs"
        case practiceSets = "practice_sets"
        case practiceAttempts = "practice_attempts"
        case subjects
        case knowledgePoints = "knowledge_points"
        case knowledgeEdges = "knowledge_edges"
        case curricula
        case kpMappings = "kp_mappings"
        case competitionTracks = "competition_tracks"
        case competitionNodes = "competition_nodes"
        case competitionEdges = "competition_edges"

        init?(entityType: String) {
            switch entityType {
            case "mistake", "mistakes": self = .mistakes
            case "tag", "tags": self = .tags
            case "review_plan", "review_plans": self = .reviewPlans
            case "review_log", "review_logs": self = .reviewLogs
            case "practice_set", "practice_sets", "bank_practice_set": self = .practiceSets
            case "practice_attempt", "practice_attempts", "bank_practice_attempt": self = .practiceAttempts
            case "subject", "subjects": self = .subjects
            case "knowledge_point", "knowledge_points": self = .knowledgePoints
            case "knowledge_edge", "knowledge_edges": self = .knowledgeEdges
            case "curriculum", "curricula": self = .curricula
            case "kp_mapping", "kp_mappings": self = .kpMappings
            case "competition_track": self = .competitionTracks
            case "competition_node": self = .competitionNodes
            case "competition_edge": self = .competitionEdges
            default: return nil
            }
        }

        static func tables(for scope: SyncScope) -> [EntityTable] {
            switch scope {
            case .userData: return [.mistakes, .tags]
            case .reviewData: return [.reviewPlans, .reviewLogs]
            case .practiceData: return [.practiceSets, .practiceAttempts]
            case .catalog: return [.subjects, .curricula, .knowledgePoints, .knowledgeEdges, .kpMappings, .competitionTracks, .competitionNodes, .competitionEdges]
            }
        }

        var scope: SyncScope {
            switch self {
            case .mistakes, .tags: return .userData
            case .reviewPlans, .reviewLogs: return .reviewData
            case .practiceSets, .practiceAttempts: return .practiceData
            case .subjects, .curricula, .knowledgePoints, .knowledgeEdges, .kpMappings, .competitionTracks, .competitionNodes, .competitionEdges: return .catalog
            }
        }

        var hasSyncStatus: Bool { scope != .catalog }
        var entityTypes: [String] {
            self == .curricula ? ["curriculum", rawValue] : [String(rawValue.dropLast()), rawValue]
        }
    }

    // MARK: - 编解码辅助

    static func encodePayload(_ value: JSONValue) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    static func decodePayload(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    // MARK: - 游标（§2）

    public func cursor(for scope: SyncScope) async throws -> Int64 {
        try await dbQueue.read { db in
            try Int64.fetchOne(
                db, sql: "SELECT cursor FROM sync_state WHERE scope = ?",
                arguments: [scope.rawValue]
            ) ?? 0
        }
    }

    public func setCursor(_ cursor: Int64, for scope: SyncScope) async throws {
        try await dbQueue.write { db in
            try upsertCursor(db, scope: scope, cursor: cursor)
        }
    }

    private func upsertCursor(_ db: Database, scope: SyncScope, cursor: Int64) throws {
        try db.execute(sql: """
            INSERT INTO sync_state (scope, cursor, last_synced_at) VALUES (?, ?, ?)
            ON CONFLICT(scope) DO UPDATE SET
                cursor = excluded.cursor,
                last_synced_at = excluded.last_synced_at
            """, arguments: [scope.rawValue, cursor, ISODate.string(Date())])
    }

    // MARK: - 上行队列

    /// 往 PENDING 队列写入 mutation（本地编辑由 App/Repository 层调用）。
    public func enqueue(_ mutation: Mutation, scope: SyncScope) async throws {
        try await dbQueue.write { db in
            try insertMutation(db, mutation: mutation, scope: scope)
        }
    }

    /// write 事务内复用的入队实现
    func insertMutation(_ db: Database, mutation: Mutation, scope: SyncScope) throws {
        let payloadText = try mutation.payload.map(Self.encodePayload)
        try db.execute(sql: """
            INSERT OR REPLACE INTO mutations
                (mutation_id, scope, entity_type, entity_id, op, base_seq,
                 client_updated_at, payload, status, sync_seq)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'PENDING', NULL)
            """, arguments: [
                mutation.mutationID.uuidString.lowercased(),
                scope.rawValue,
                mutation.entityType,
                mutation.entityID.uuidString.lowercased(),
                mutation.op.rawValue,
                mutation.baseSeq,
                ISODate.string(mutation.clientUpdatedAt),
                payloadText,
            ])
    }

    public func pendingMutations(for scope: SyncScope, limit: Int) async throws -> [Mutation] {
        try await dbQueue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM mutations
                WHERE scope = ? AND status = 'PENDING'
                ORDER BY client_updated_at ASC, mutation_id ASC
                LIMIT ?
                """, arguments: [scope.rawValue, limit])
            return try rows.map { row -> Mutation in
                let payloadText: String? = row["payload"]
                let clientUpdatedAtText: String = row["client_updated_at"]
                guard let clientUpdatedAt = ISODate.date(clientUpdatedAtText) else {
                    throw DatabaseError(
                        resultCode: .SQLITE_CONSTRAINT,
                        message: "mutations.client_updated_at 非法: \(clientUpdatedAtText)"
                    )
                }
                let mutationIDText: String = row["mutation_id"]
                let entityIDText: String = row["entity_id"]
                // 损坏行（非法 UUID）不能静默换随机 UUID——幂等键错乱会
                // 导致服务端重复裁决/实体错绑；抛错由上层走 §8.3 重建路径。
                guard let mutationID = UUID(uuidString: mutationIDText) else {
                    throw DatabaseError(
                        resultCode: .SQLITE_CONSTRAINT,
                        message: "mutations.mutation_id 非法: \(mutationIDText)"
                    )
                }
                guard let entityID = UUID(uuidString: entityIDText) else {
                    throw DatabaseError(
                        resultCode: .SQLITE_CONSTRAINT,
                        message: "mutations.entity_id 非法: \(entityIDText)"
                    )
                }
                let opText: String = row["op"]
                return Mutation(
                    mutationID: mutationID,
                    entityType: row["entity_type"],
                    entityID: entityID,
                    op: MutationOp(rawValue: opText) ?? .update,
                    baseSeq: row["base_seq"],
                    clientUpdatedAt: clientUpdatedAt,
                    payload: try payloadText.map(Self.decodePayload)
                )
            }
        }
    }

    public func markSynced(mutationID: UUID, syncSeq: Int64) async throws {
        try await dbQueue.write { db in
            guard let (entityType, entityID) = try mutationEntity(db, mutationID: mutationID) else { return }
            guard let scope = try mutationScope(db, mutationID: mutationID) else { return }
            try db.execute(sql: """
                UPDATE mutations SET status = 'SYNCED', sync_seq = ? WHERE mutation_id = ?
                """, arguments: [syncSeq, mutationID.uuidString.lowercased()])
            try refreshOverlay(db, scope: scope, entityType: entityType,
                               id: entityID.uuidString.lowercased(), syncSeq: syncSeq)
        }
    }

    public func markFailed(mutationID: UUID) async throws {
        try await markFailed(mutationID: mutationID, code: nil, message: nil)
    }

    public func markFailed(mutationID: UUID, code: String?, message: String?) async throws {
        // §9.2：FAILED 死信（本库记 DEAD），不阻塞后续条目
        try await dbQueue.write { db in
            guard let (entityType, entityID) = try mutationEntity(db, mutationID: mutationID) else { return }
            guard let scope = try mutationScope(db, mutationID: mutationID) else { return }
            try db.execute(sql: """
                UPDATE mutations SET status = 'DEAD', error_code = ?, error_message = ? WHERE mutation_id = ?
                """, arguments: [code, message, mutationID.uuidString.lowercased()])
            try refreshOverlay(db, scope: scope, entityType: entityType,
                               id: entityID.uuidString.lowercased(), syncSeq: 0)
        }
    }

    private func mutationEntity(_ db: Database, mutationID: UUID) throws -> (entityType: String, entityID: UUID)? {
        guard let row = try Row.fetchOne(
            db, sql: "SELECT entity_type, entity_id FROM mutations WHERE mutation_id = ?",
            arguments: [mutationID.uuidString.lowercased()]
        ) else { return nil }
        let entityType: String = row["entity_type"]
        guard let entityID = UUID(uuidString: row["entity_id"]) else { return nil }
        return (entityType, entityID)
    }

    private func mutationScope(_ db: Database, mutationID: UUID) throws -> SyncScope? {
        try String.fetchOne(db, sql: "SELECT scope FROM mutations WHERE mutation_id = ?",
                            arguments: [mutationID.uuidString.lowercased()]).flatMap(SyncScope.init(rawValue:))
    }

    private func entityMutations(_ db: Database, scope: SyncScope, type: String, id: String) throws -> [Row] {
        let aliases = EntityTable(entityType: type)?.entityTypes ?? [type, type]
        return try Row.fetchAll(db, sql: """
            SELECT * FROM mutations WHERE scope = ? AND entity_type IN (?, ?) AND entity_id = ?
                AND status IN ('PENDING', 'DEAD') ORDER BY rowid
            """, arguments: [scope.rawValue, aliases[0], aliases[1], id])
    }

    private func refreshOverlay(_ db: Database, scope: SyncScope, entityType: String, id: String, syncSeq: Int64, preserveStatus: Bool = false) throws {
        guard let table = EntityTable(entityType: entityType), table.scope == scope else { return }
        let current = try Int64.fetchOne(db, sql: "SELECT sync_seq FROM \(table.rawValue) WHERE id = ?",
                                        arguments: [id]) ?? 0
        let seq = max(current, syncSeq)
        try db.execute(sql: """
            UPDATE mutations SET base_seq = MAX(base_seq, ?)
            WHERE scope = ? AND entity_type IN (?, ?) AND entity_id = ? AND status IN ('PENDING', 'DEAD')
            """, arguments: [seq, scope.rawValue, table.entityTypes[0], table.entityTypes[1], id])
        let queue = try entityMutations(db, scope: scope, type: entityType, id: id)
        let status = queue.contains { ($0["status"] as String) == "PENDING" } ? "PENDING" : queue.isEmpty ? "SYNCED" : "FAILED"
        let statusSQL = table.hasSyncStatus && !(preserveStatus && queue.isEmpty) ? ", sync_status = '\(status)'" : ""
        try db.execute(sql: "UPDATE \(table.rawValue) SET sync_seq = ?\(statusSQL) WHERE id = ?",
                       arguments: [seq, id])
    }

    // MARK: - 死信处理（§9.2：FAILED 死信支持手动重试/丢弃）

    /// 手动重试：mutation DEAD → PENDING 等下轮 push；对应业务实体 sync_status FAILED → PENDING。
    public func retryDeadMutation(mutationID: UUID) async throws {
        try await dbQueue.write { db in
            guard let (entityType, entityID) = try mutationEntity(db, mutationID: mutationID) else { return }
            try db.execute(sql: """
                UPDATE mutations SET status = 'PENDING' WHERE mutation_id = ? AND status = 'DEAD'
                """, arguments: [mutationID.uuidString.lowercased()])
            if let table = EntityTable(entityType: entityType) {
                try db.execute(sql: """
                    UPDATE \(table.rawValue) SET sync_status = 'PENDING'
                    WHERE id = ? AND sync_status = 'FAILED'
                    """, arguments: [entityID.uuidString.lowercased()])
            }
        }
    }

    /// 手动丢弃：删除队列条目（放弃本次本地修改的上行）；本地数据保留，
    /// 业务实体 sync_status 归 SYNCED 以消除 FAILED 角标——与服务端的分歧
    /// 由后续下行按 §6 冲突规则收敛（服务端权威覆盖）。
    public func discardDeadMutation(mutationID: UUID) async throws {
        try await dbQueue.write { db in
            guard let (entityType, entityID) = try mutationEntity(db, mutationID: mutationID) else { return }
            try db.execute(sql: "DELETE FROM mutations WHERE mutation_id = ?",
                           arguments: [mutationID.uuidString.lowercased()])
            if let table = EntityTable(entityType: entityType) {
                try db.execute(sql: """
                    UPDATE \(table.rawValue) SET sync_status = 'SYNCED'
                    WHERE id = ? AND sync_status = 'FAILED'
                    """, arguments: [entityID.uuidString.lowercased()])
            }
        }
    }

    // MARK: - 冲突解决（§6.3，单事务：快照 → 覆盖 → 标 SYNCED）

    public func resolveConflict(
        mutationID: UUID,
        entityType: String,
        entityID: UUID,
        serverVersion: JSONValue,
        syncSeq: Int64
    ) async throws {
        let serverText = try Self.encodePayload(serverVersion)
        let idText = entityID.uuidString.lowercased()
        try await dbQueue.write { db in
            if let table = EntityTable(entityType: entityType) {
                let scope = try mutationScope(db, mutationID: mutationID) ?? table.scope
                guard table.scope == scope else { return }
                let queue = try entityMutations(db, scope: scope, type: entityType, id: idText)
                let adjudicated = queue.first { ($0["mutation_id"] as String) == mutationID.uuidString.lowercased() }
                let remaining = queue.filter { ($0["mutation_id"] as String) != mutationID.uuidString.lowercased() }
                let local = try Row.fetchOne(db, sql: "SELECT * FROM \(table.rawValue) WHERE id = ?", arguments: [idText])
                let currentSeq: Int64 = local?["sync_seq"] ?? 0
                let dirty = table.hasSyncStatus && local.map { ($0["sync_status"] as String) != "SYNCED" } == true
                let replace = local == nil || syncSeq >= currentSeq || dirty
                let displaced: String? = remaining.isEmpty && replace ? local?["payload"] : adjudicated?["payload"]
                // 1. 本地被覆盖版本存入 local_snapshots（「历史版本」可找回）
                if let displaced {
                    try db.execute(sql: """
                        INSERT INTO local_snapshots
                            (entity_type, entity_id, payload, overwritten_by_seq, created_at, scope)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """, arguments: [entityType, idText, displaced, syncSeq, ISODate.string(Date()), scope.rawValue])
                }
                try db.execute(sql: """
                    UPDATE mutations SET status = 'SYNCED', sync_seq = ? WHERE mutation_id = ?
                    """, arguments: [syncSeq, mutationID.uuidString.lowercased()])
                if !remaining.isEmpty {
                    try refreshOverlay(db, scope: scope, entityType: entityType, id: idText, syncSeq: syncSeq)
                } else if let deletedAt = serverVersion["deleted_at"], deletedAt != .null, replace {
                    try db.execute(sql: "DELETE FROM \(table.rawValue) WHERE id = ?", arguments: [idText])
                } else if replace {
                    try upsertEntity(db, table: table, idText: idText, payloadText: serverText,
                                     payload: serverVersion, syncSeq: max(currentSeq, syncSeq), syncStatus: "SYNCED",
                                     updatedAt: nil)
                }
                // 快照保留 7 天，随写路径顺手清理
                let cutoff = ISODate.string(Date().addingTimeInterval(-7 * 86400))
                try db.execute(sql: "DELETE FROM local_snapshots WHERE created_at < ?",
                               arguments: [cutoff])
            }
            // 3. 队列条目标 SYNCED（未知 entity_type 也要推进队列）
            try db.execute(sql: """
                UPDATE mutations SET status = 'SYNCED', sync_seq = ? WHERE mutation_id = ?
                """, arguments: [syncSeq, mutationID.uuidString.lowercased()])
        }
    }

    public func resolveDuplicate(
        entityType: String,
        discardedEntityID: UUID,
        existingEntityID: UUID,
        serverVersion: JSONValue,
        syncSeq: Int64
    ) async throws {
        let serverText = try Self.encodePayload(serverVersion)
        try await dbQueue.write { db in
            guard let table = EntityTable(entityType: entityType), table.scope == .userData else { return }
            let discardedID = discardedEntityID.uuidString.lowercased()
            let existingID = existingEntityID.uuidString.lowercased()
            try db.execute(sql: """
                DELETE FROM mutations WHERE scope = 'user_data'
                    AND entity_type IN (?, ?) AND entity_id = ?
                """, arguments: [table.entityTypes[0], table.entityTypes[1], discardedID])
            try db.execute(sql: "DELETE FROM \(table.rawValue) WHERE id = ?", arguments: [discardedID])
            let queue = try entityMutations(db, scope: .userData, type: entityType, id: existingID)
            let currentSeq = try Int64.fetchOne(db, sql: "SELECT sync_seq FROM \(table.rawValue) WHERE id = ?",
                                                arguments: [existingID]) ?? 0
            if !queue.isEmpty {
                try refreshOverlay(db, scope: .userData, entityType: entityType, id: existingID, syncSeq: syncSeq)
            } else {
                try upsertEntity(db, table: table, idText: existingID, payloadText: serverText,
                                 payload: serverVersion, syncSeq: max(currentSeq, syncSeq), syncStatus: "SYNCED",
                                 updatedAt: nil)
            }
        }
    }

    // MARK: - 下行应用（§5.2，单事务：整批变更 + 游标提交）

    public func applyChanges(_ changes: [PullChange], nextCursor: Int64, scope: SyncScope) async throws {
        try await dbQueue.write { db in
            for change in changes.sorted(by: { $0.syncSeq < $1.syncSeq }) {
                // 未知 entity_type 忽略并继续，游标照常前进（§10）
                guard let table = EntityTable(entityType: change.entityType), table.scope == scope else { continue }
                // id 按原始文本落库：catalog 实体 id 是整数，硬转 UUID 会丢数据（§7）
                let idText = change.entityIDText
                let queue = try entityMutations(db, scope: scope, type: change.entityType, id: idText)
                let local = try Row.fetchOne(db, sql: "SELECT * FROM \(table.rawValue) WHERE id = ?", arguments: [idText])
                let dirty = table.hasSyncStatus && local.map { ($0["sync_status"] as String) != "SYNCED" } == true
                if !queue.isEmpty || dirty {
                    try refreshOverlay(db, scope: scope, entityType: change.entityType, id: idText, syncSeq: change.syncSeq, preserveStatus: true)
                    continue
                }
                if let local, (local["sync_seq"] as Int64) > change.syncSeq { continue }
                switch change.op {
                case .upsert:
                    guard let payload = change.payload else { continue }
                    let text = try Self.encodePayload(payload)
                    try upsertEntity(db, table: table, idText: idText, payloadText: text,
                                     payload: payload, syncSeq: change.syncSeq, syncStatus: "SYNCED",
                                     updatedAt: change.updatedAt)
                case .delete:
                    // 软删 tombstone 与变更同序列（§5.2）：payload 为 null，
                    // 按 entity_id 删本地行；tags 与 mistakes 同路（单复数别名均已路由）。
                    // 重复下发/删不存在的 id 是幂等空操作，游标照常前进。
                    try db.execute(sql: "DELETE FROM \(table.rawValue) WHERE id = ?",
                                   arguments: [idText])
                }
            }
            // 全部成功后才提交 cursor（本 write 即单事务，§5.2）
            try upsertCursor(db, scope: scope, cursor: nextCursor)
        }
    }

    /// 各业务表的 upsert：payload 全文 + 从 JSON 提取索引列。
    private func upsertEntity(
        _ db: Database,
        table: EntityTable,
        idText: String,
        payloadText: String,
        payload: JSONValue,
        syncSeq: Int64,
        syncStatus: String,
        updatedAt: Date?
    ) throws {
        switch table {
        case .mistakes:
            let subjectID = payload["subject_id"]?.intValue
            let difficulty = payload["difficulty"]?.intValue
            try db.execute(sql: """
                INSERT INTO mistakes (id, subject_id, difficulty, payload, sync_status, sync_seq, deleted, local_updated_at)
                VALUES (?, ?, ?, ?, ?, ?, 0, ?)
                ON CONFLICT(id) DO UPDATE SET
                    subject_id = excluded.subject_id,
                    difficulty = excluded.difficulty,
                    payload = excluded.payload,
                    sync_status = excluded.sync_status,
                    sync_seq = excluded.sync_seq,
                    deleted = 0,
                    local_updated_at = excluded.local_updated_at
                """, arguments: [idText, subjectID, difficulty, payloadText, syncStatus, syncSeq,
                                 updatedAt.map(ISODate.string)])
        case .tags:
            try db.execute(sql: """
                INSERT INTO tags (id, name, sort_order, payload, sync_status, sync_seq, local_updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    sort_order = excluded.sort_order,
                    payload = excluded.payload,
                    sync_status = excluded.sync_status,
                    sync_seq = excluded.sync_seq,
                    local_updated_at = excluded.local_updated_at
                """, arguments: [idText, payload["name"]?.stringValue,
                                 payload["sort_order"]?.intValue ?? 0, payloadText,
                                 syncStatus, syncSeq, updatedAt.map(ISODate.string)])
        case .reviewPlans:
            try db.execute(sql: """
                INSERT INTO review_plans (id, mistake_id, next_review_at, payload, sync_seq)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    mistake_id = excluded.mistake_id,
                    next_review_at = excluded.next_review_at,
                    payload = excluded.payload,
                    sync_seq = excluded.sync_seq
                """, arguments: [idText,
                                 payload["mistake_id"]?.stringValue?.lowercased(),
                                 payload["next_review_at"]?.stringValue,
                                 payloadText, syncSeq])
        case .reviewLogs:
            try db.execute(sql: """
                INSERT INTO review_logs (id, plan_id, mistake_id, payload, sync_status, sync_seq)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    plan_id = excluded.plan_id,
                    mistake_id = excluded.mistake_id,
                    payload = excluded.payload,
                    sync_status = excluded.sync_status,
                    sync_seq = excluded.sync_seq
                """, arguments: [idText,
                                 payload["plan_id"]?.stringValue?.lowercased(),
                                 payload["mistake_id"]?.stringValue?.lowercased(),
                                 payloadText, syncStatus, syncSeq])
        case .practiceSets:
            try db.execute(sql: """
                INSERT INTO practice_sets (id, payload, sync_seq) VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET payload = excluded.payload, sync_seq = excluded.sync_seq
                """, arguments: [idText, payloadText, syncSeq])
        case .practiceAttempts:
            try db.execute(sql: """
                INSERT INTO practice_attempts (id, set_id, payload, sync_status, sync_seq, score_ratio)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    set_id = excluded.set_id,
                    payload = excluded.payload,
                    sync_status = excluded.sync_status,
                    sync_seq = excluded.sync_seq,
                    score_ratio = excluded.score_ratio
                """, arguments: [idText,
                                 (payload["set_id"] ?? payload["practice_set_id"])?.stringValue?.lowercased(),
                                 payloadText, syncStatus, syncSeq, payload["score_ratio"]?.doubleValue])
        // catalog 三表仅下行（§7）：无 sync_status 列，落库即 SYNCED 语义
        case .subjects:
            try db.execute(sql: """
                INSERT INTO subjects (id, payload, sync_seq) VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET payload = excluded.payload, sync_seq = excluded.sync_seq
                """, arguments: [idText, payloadText, syncSeq])
        case .knowledgePoints:
            try db.execute(sql: """
                INSERT INTO knowledge_points (id, subject_id, parent_id, payload, sync_seq)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    subject_id = excluded.subject_id,
                    parent_id = excluded.parent_id,
                    payload = excluded.payload,
                    sync_seq = excluded.sync_seq
                """, arguments: [idText,
                                 payload["subject_id"]?.intValue,
                                 payload["parent_id"]?.intValue,
                                 payloadText, syncSeq])
        case .knowledgeEdges:
            try db.execute(sql: """
                INSERT INTO knowledge_edges (id, from_kp, to_kp, payload, sync_seq)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    from_kp = excluded.from_kp,
                    to_kp = excluded.to_kp,
                    payload = excluded.payload,
                    sync_seq = excluded.sync_seq
                """, arguments: [idText,
                                 payload["from_kp"]?.intValue,
                                 payload["to_kp"]?.intValue,
                                 payloadText, syncSeq])
        case .curricula:
            try db.execute(sql: """
                INSERT INTO curricula (id, subject_id, payload, sync_seq) VALUES (?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    subject_id = excluded.subject_id,
                    payload = excluded.payload,
                    sync_seq = excluded.sync_seq
                """, arguments: [idText, payload["subject_id"]?.intValue, payloadText, syncSeq])
        case .kpMappings:
            try db.execute(sql: """
                INSERT INTO kp_mappings (id, from_kp, to_kp, payload, sync_seq)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    from_kp = excluded.from_kp,
                    to_kp = excluded.to_kp,
                    payload = excluded.payload,
                    sync_seq = excluded.sync_seq
                """, arguments: [idText,
                                 payload["from_kp"]?.intValue,
                                 payload["to_kp"]?.intValue,
                                 payloadText, syncSeq])
        case .competitionTracks:
            try db.execute(sql: """
                INSERT INTO competition_tracks (id, payload, sync_seq) VALUES (?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET payload = excluded.payload, sync_seq = excluded.sync_seq
                """, arguments: [idText, payloadText, syncSeq])
        case .competitionNodes:
            try db.execute(sql: """
                INSERT INTO competition_nodes (id, track_id, parent_id, payload, sync_seq) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET track_id = excluded.track_id, parent_id = excluded.parent_id,
                    payload = excluded.payload, sync_seq = excluded.sync_seq
                """, arguments: [idText, payload["track_id"]?.intValue, payload["parent_id"]?.intValue, payloadText, syncSeq])
        case .competitionEdges:
            try db.execute(sql: """
                INSERT INTO competition_edges (id, from_kp, to_kp, payload, sync_seq) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET from_kp = excluded.from_kp, to_kp = excluded.to_kp,
                    payload = excluded.payload, sync_seq = excluded.sync_seq
                """, arguments: [idText, payload["from_kp"]?.intValue, payload["to_kp"]?.intValue, payloadText, syncSeq])
        }
    }

    // MARK: - 清库重建（§8.2/§8.3）

    public func clearScope(_ scope: SyncScope) async throws {
        try await dbQueue.write { db in
            for table in EntityTable.tables(for: scope) {
                try db.execute(sql: "DELETE FROM \(table.rawValue)")
            }
            try db.execute(sql: "DELETE FROM mutations WHERE scope = ?",
                           arguments: [scope.rawValue])
            try upsertCursor(db, scope: scope, cursor: 0)
        }
    }

    public func rebuildScope(_ scope: SyncScope) async throws {
        try await dbQueue.write { db in
            for table in EntityTable.tables(for: scope) {
                let rows = try Row.fetchAll(db, sql: "SELECT * FROM \(table.rawValue)")
                for row in rows {
                    if table.hasSyncStatus && (row["sync_status"] as String) != "SYNCED" { continue }
                    let id: String = row["id"]
                    let queued = try Row.fetchAll(db, sql: """
                        SELECT entity_type FROM mutations WHERE scope = ? AND entity_id = ?
                            AND status IN ('PENDING', 'DEAD')
                        """, arguments: [scope.rawValue, id])
                    if queued.contains(where: { EntityTable(entityType: $0["entity_type"]) == table }) { continue }
                    try db.execute(sql: "DELETE FROM \(table.rawValue) WHERE id = ?", arguments: [id])
                }
            }
            try upsertCursor(db, scope: scope, cursor: 0)
        }
    }

    // MARK: - 登出清库（换号隐私边界：全量清除，含 PENDING 队列与游标）

    public func resetAll() async throws {
        try await dbQueue.write { db in
            for table in EntityTable.allCases {
                try db.execute(sql: "DELETE FROM \(table.rawValue)")
            }
            try db.execute(sql: "DELETE FROM local_snapshots")
            try db.execute(sql: "DELETE FROM mutations")
            // 游标归零：清空 sync_state 行（cursor(for:) 对无记录 scope 返回 0）
            try db.execute(sql: "DELETE FROM sync_state")
        }
    }
}
