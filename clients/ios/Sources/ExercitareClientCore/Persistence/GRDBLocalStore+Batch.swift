import Foundation
import GRDB

/// 批量操作（POST /mistakes/batch 的离线等价）：本地落库 + mutation 入队，由同步上行。
public enum MistakeBatchAction: Hashable, Sendable {
    case addTag(UUID)
    case removeTag(UUID)
    case archive
    case unarchive
    case delete
}

public struct MistakeBatchItemResult: Hashable, Sendable, Decodable {
    public enum Status: String, Sendable { case ok, notFound = "not_found", error }
    public var id: UUID
    public var status: Status
    /// 是否真的改变了状态（幂等重复操作为 false）
    public var changed: Bool
    public var code: String?
    public var message: String?
    public var syncSeq: Int64?

    public init(id: UUID, status: Status, changed: Bool, code: String?, message: String? = nil, syncSeq: Int64? = nil) {
        self.id = id
        self.status = status
        self.changed = changed
        self.code = code
        self.message = message
        self.syncSeq = syncSeq
    }

    enum CodingKeys: String, CodingKey {
        case id, status, changed, code, message
        case syncSeq = "sync_seq"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let idText = try c.decode(String.self, forKey: .id)
        guard let id = UUID(uuidString: idText) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "非法 UUID")
        }
        self.id = id
        status = Status(rawValue: try c.decodeIfPresent(String.self, forKey: .status) ?? "") ?? .error
        changed = try c.decodeIfPresent(Bool.self, forKey: .changed) ?? false
        code = try c.decodeIfPresent(String.self, forKey: .code)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        syncSeq = try c.decodeIfPresent(Int64.self, forKey: .syncSeq)
    }
}

public struct MistakeBatchResult: Hashable, Sendable, Decodable {
    public var results: [MistakeBatchItemResult]

    public init(results: [MistakeBatchItemResult]) { self.results = results }
    public var succeeded: Int { results.filter { $0.status == .ok }.count }
    public var failed: Int { results.count - succeeded }

    enum CodingKeys: String, CodingKey { case results }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = try c.decodeIfPresent([MistakeBatchItemResult].self, forKey: .results) ?? []
    }

    /// 失败项的首个可展示文案（用于提示）
    public var firstFailureMessage: String? {
        results.first { $0.status != .ok }.map {
            TagRules.message(forCode: $0.code) ?? ($0.status == .notFound ? "错题不存在或已删除" : "操作失败")
        }
    }
}

extension GRDBLocalStore {
    /// 单事务批量处理 ≤100 道错题；逐项给结果，部分成功不抛错（对齐服务端 200 部分成功）。
    public func applyLocalBatch(ids: [UUID], action: MistakeBatchAction, now: Date = Date()) async throws -> MistakeBatchResult {
        guard ids.count <= TagRules.maxBatchIDs else { throw TagRules.Violation.batchTooLarge }
        var seen = Set<UUID>()
        let unique = ids.filter { seen.insert($0).inserted }
        return try await dbQueue.write { db in
            if case .addTag(let tagID) = action {
                let exists = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM tags WHERE id = ?)",
                                               arguments: [tagID.uuidString.lowercased()]) == true
                guard exists else { throw TagRules.Violation.notFound }
            }
            var results: [MistakeBatchItemResult] = []
            for id in unique {
                let idText = id.uuidString.lowercased()
                guard let row = try Row.fetchOne(
                    db, sql: "SELECT payload, sync_seq FROM mistakes WHERE id = ? AND deleted = 0", arguments: [idText]
                ), let mistake0 = try? JSONCoding.makeDecoder().decode(
                    Mistake.self, from: Data((row["payload"] as String).utf8)) else {
                    results.append(.init(id: id, status: .notFound, changed: false, code: nil))
                    continue
                }
                let baseSeq: Int64 = row["sync_seq"]
                var mistake = mistake0
                var changed = true
                switch action {
                case .addTag(let tagID):
                    var tags = mistake.tagIDs ?? []
                    if tags.contains(tagID) {
                        changed = false
                    } else if tags.count >= TagRules.maxTagsPerMistake {
                        results.append(.init(id: id, status: .error, changed: false,
                                             code: TagRules.Violation.limitPerMistake.rawValue))
                        continue
                    } else {
                        tags.append(tagID)
                        mistake.tagIDs = tags
                    }
                case .removeTag(let tagID):
                    let before = mistake.tagIDs ?? []
                    changed = before.contains(tagID)
                    mistake.tagIDs = before.filter { $0 != tagID }
                case .archive:
                    changed = mistake.archivedAt == nil
                    if changed { mistake.archivedAt = now }
                case .unarchive:
                    changed = mistake.archivedAt != nil
                    mistake.archivedAt = nil
                case .delete:
                    try db.execute(
                        sql: "UPDATE mistakes SET deleted = 1, sync_status = 'PENDING', local_updated_at = ? WHERE id = ?",
                        arguments: [ISODate.string(now), idText])
                    try insertMutation(db, mutation: Mutation(
                        entityType: "mistake", entityID: id, op: .delete, baseSeq: baseSeq, clientUpdatedAt: now),
                        scope: .userData)
                    results.append(.init(id: id, status: .ok, changed: true, code: nil))
                    continue
                }
                if changed {
                    let data = try JSONCoding.makeEncoder().encode(mistake)
                    try db.execute(sql: """
                        UPDATE mistakes SET payload = ?, sync_status = 'PENDING', local_updated_at = ? WHERE id = ?
                        """, arguments: [String(decoding: data, as: UTF8.self), ISODate.string(now), idText])
                    try insertMutation(db, mutation: Mutation(
                        entityType: "mistake", entityID: id, op: .update, baseSeq: baseSeq, clientUpdatedAt: now,
                        payload: try Self.mistakeMutationPayload(
                            subjectID: mistake.subjectID, content: mistake.content, source: mistake.source,
                            difficulty: mistake.difficulty, kpIDs: mistake.kpIDs ?? [], tagIDs: mistake.tagIDs ?? [],
                            archived: mistake.isArchived)),
                        scope: .userData)
                }
                results.append(.init(id: id, status: .ok, changed: changed, code: nil))
            }
            return MistakeBatchResult(results: results)
        }
    }

    /// 每个标签被未删除错题引用的次数（离线时标签管理页的计数来源）
    public func tagMistakeCounts() async throws -> [UUID: Int] {
        TagCounts.unarchived(try await fetchMistakes())
    }
}
