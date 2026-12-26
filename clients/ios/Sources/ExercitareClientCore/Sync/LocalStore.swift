import Foundation

/// 本地持久化抽象（SSOT：本地数据库是唯一事实来源，SYNC_PROTOCOL.md §1）。
///
/// 正式实现建议 GRDB（SQLite schema 与四端一致，ARCHITECTURE.md §4.4）；
/// 测试用内存实现即可。所有方法应在单事务语义下工作，
/// 特别是 applyChanges——「按 sync_seq 顺序应用，全部成功后才提交 cursor 更新」（§5.2）。
public protocol LocalStore: Sendable {

    // MARK: 游标（本地表 sync_state(scope, cursor, last_synced_at)，§2）

    /// 游标语义：已成功应用的最大 sync_seq。无记录时返回 0。
    func cursor(for scope: SyncScope) async throws -> Int64

    /// 提交游标（仅在对应批次变更全部落库后调用）。
    func setCursor(_ cursor: Int64, for scope: SyncScope) async throws

    // MARK: 上行队列（PENDING 变更）

    /// 取某 scope 的待推送 mutation（PENDING），按客户端发生时间排序。
    /// 同一实体在批内必须按时间顺序排列（§4.1 约束由这里保证）。
    func pendingMutations(for scope: SyncScope, limit: Int) async throws -> [Mutation]

    /// push 返回 applied/duplicate：标记 SYNCED 并记录服务端 sync_seq。
    func markSynced(mutationID: UUID, syncSeq: Int64) async throws

    /// push 返回 error：标记 FAILED（UI 角标提示，支持手动重试/丢弃，§9.2）。
    func markFailed(mutationID: UUID) async throws

    /// 同 markFailed，并记录服务端条目级 error 的 code/message（死信页展示原因）。
    func markFailed(mutationID: UUID, code: String?, message: String?) async throws

    /// push 返回 conflict（§6.3）：
    /// 1. 把本地被覆盖版本存入 local_snapshots（保留 7 天，「历史版本」可找回）
    /// 2. 只确认 mutationID；保留后续本地编辑/删除并重设 base_seq
    /// 3. 没有剩余本地变更时才应用 serverVersion（含 tombstone）
    func resolveConflict(
        mutationID: UUID,
        entityType: String,
        entityID: UUID,
        serverVersion: JSONValue,
        syncSeq: Int64
    ) async throws

    /// 重复创建：删除候选及其待上行队列，保留服务端返回的既有实体。
    func resolveDuplicate(
        entityType: String,
        discardedEntityID: UUID,
        existingEntityID: UUID,
        serverVersion: JSONValue,
        syncSeq: Int64
    ) async throws

    // MARK: 下行应用

    /// 单事务应用一批下行变更并提交新游标（§5.2：按 sync_seq 顺序、全部成功才提交）。
    func applyChanges(_ changes: [PullChange], nextCursor: Int64, scope: SyncScope) async throws

    /// Destructive scope reset for logout callers, including mutation queues.
    func clearScope(_ scope: SyncScope) async throws

    /// Reset remote cache/cursor while retaining local overlays, dead letters and snapshots.
    func rebuildScope(_ scope: SyncScope) async throws

    /// 登出/换号：清空全部本地数据（含 PENDING 上行队列），sync 游标归零。
    /// 与 clearScope 不同，这是隐私边界——清不净会导致换号串数据，必须全量清除。
    func resetAll() async throws
}

extension LocalStore {
    public func markFailed(mutationID: UUID, code: String?, message: String?) async throws {
        try await markFailed(mutationID: mutationID)
    }
}
