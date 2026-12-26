import Foundation

/// 同步远端抽象（生产实现为 APIClient 的 sync 部分；测试用桩）。
public protocol SyncAPI: Sendable {
    /// POST /sync/push（单批 ≤200 条，逐条裁决）
    func push(scope: SyncScope, mutations: [Mutation]) async throws -> PushBatchResult
    /// GET /sync/pull?scope&cursor&limit
    /// 游标过期时必须抛出 SyncError.cursorExpired（HTTP 410，§8.2）
    func pull(scope: SyncScope, cursor: Int64, limit: Int) async throws -> PullPage
}

/// 同步层错误分类（对齐 SYNC_PROTOCOL.md §12 错误码）。
public enum SyncError: Error, Equatable, Sendable {
    /// HTTP 410 CURSOR_EXPIRED：服务端变更序列窗口（90 天）已截断到 minAvailableSeq 之后
    case cursorExpired(minAvailableSeq: Int64)
    /// HTTP 401 TOKEN_EXPIRED（刷新 token 后由调用方重试）
    case tokenExpired
    /// HTTP 429 RATE_LIMITED（按 Retry-After 退避）
    case rateLimited(retryAfterSeconds: Int?)
    /// HTTP 5xx 服务端故障（指数退避：1s→2s→…→max 5min，抖动 ±20%）
    case serverError(status: Int)
    /// 其他传输层错误
    case transport(String)
}

extension SyncError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .cursorExpired(let seq): "同步游标已过期（最早可用序列 \(seq)）"
        case .tokenExpired: "登录已过期"
        case .rateLimited(let sec): "请求过于频繁" + (sec.map { "，\($0) 秒后重试" } ?? "")
        case .serverError(let status): "服务端错误（HTTP \(status)）"
        case .transport(let message): "网络错误：\(message)"
        }
    }
}

/// syncAll 的单 scope 失败汇总：单 scope 失败不中断其余 scope，
/// 全部跑完后统一抛出（调度层只记日志，下轮重试）。
public struct SyncAllError: Error, Sendable {
    public struct Failure: Sendable {
        public let scope: SyncScope
        public let errorDescription: String
    }
    public let failures: [Failure]
    public init(failures: [Failure]) { self.failures = failures }
}

/// 客户端同步状态机（SYNC_PROTOCOL.md §9.1 同步循环的实现骨架）。
///
/// 循环：每个 scope 先 pushPending 再 pullLoop；catalog 域仅下行（§7），
/// catalog 先行（知识体系是其他数据的展示前提，§8.1）。触发时机（App 启动 /
/// 前台切回 / 30s 防抖 / 推送到达 / BGTaskScheduler）由上层 App 层调度，不在本类职责内。
public actor SyncEngine {
    private let store: LocalStore
    private let api: SyncAPI
    /// 每页拉取条数（≤500 硬上限）
    private let pullPageSize: Int

    public init(store: LocalStore, api: SyncAPI, pullPageSize: Int = syncPullPageLimit) {
        self.store = store
        self.api = api
        self.pullPageSize = min(pullPageSize, syncPullPageLimit)
    }

    /// 全量同步循环入口（四个 scope 可并行调用，§9.1）。
    /// catalog 先行（知识体系是其他数据的展示前提，§8.1）。
    public func syncScope(_ scope: SyncScope) async throws {
        try Task.checkCancellation()
        if scope != .catalog {
            // catalog 仅下行，无上行队列
            try await pushPending(scope: scope)
        }
        try Task.checkCancellation()
        try await pullLoop(scope: scope)
    }

    /// 同步全部 scope：catalog 先行（§8.1），其余按声明序执行。
    /// 单 scope 失败不中断其余 scope——收集错误，全部跑完后统一抛 SyncAllError。
    public func syncAll() async throws {
        let order: [SyncScope] = [.catalog, .userData, .reviewData, .practiceData]
        var failures: [SyncAllError.Failure] = []
        for scope in order {
            do {
                try await syncScope(scope)
            } catch {
                ClientLog.warning("syncAll: scope \(scope.rawValue) 失败：\(error.localizedDescription)")
                failures.append(.init(scope: scope, errorDescription: String(describing: error)))
            }
        }
        if !failures.isEmpty {
            throw SyncAllError(failures: failures)
        }
    }

    // MARK: - 上行（§4）

    /// 推送某 scope 的 PENDING 变更。单批 ≤200 条，分批循环直到队列清空；
    /// 失败条目标记 FAILED 进死信，不阻塞后续（§4.2/§9.2）。
    /// 兜底：服务端漏裁决（响应 results 缺少批内 mutation_id）的条目若连续两轮
    /// 都无进展，标记 FAILED 进死信——否则会永远停在队首让 push 死循环。
    public func pushPending(scope: SyncScope) async throws {
        /// 上一轮未获裁决的 mutation_id（队首滞留检测）
        var stalledIDs: Set<UUID> = []
        var stallRounds = 0

        while true {
            let batch = try await store.pendingMutations(for: scope, limit: syncPushBatchLimit)
            if batch.isEmpty { return }

            let response = try await api.push(scope: scope, mutations: batch)
            try Task.checkCancellation()
            var adjudicated = Set<UUID>()
            for result in response.results {
                guard let mutation = batch.first(where: { $0.mutationID == result.mutationID }) else { continue }
                adjudicated.insert(result.mutationID)
                if result.status == .duplicate && result.code == "DUPLICATE_MISTAKE" {
                    guard scope == .userData, mutation.entityType == "mistake",
                          let existingID = result.entityID, let serverVersion = result.serverVersion else {
                        try await store.markFailed(mutationID: result.mutationID,
                                                   code: "DUPLICATE_WITHOUT_SERVER_VERSION", message: result.message)
                        continue
                    }
                    try await store.resolveDuplicate(
                        entityType: mutation.entityType,
                        discardedEntityID: mutation.entityID,
                        existingEntityID: existingID,
                        serverVersion: serverVersion,
                        syncSeq: result.syncSeq ?? 0
                    )
                    continue
                }
                switch result.status {
                case .applied, .duplicate:
                    // duplicate 是幂等命中，与 applied 同等对待（§4.2）
                    if result.syncSeq == nil {
                        ClientLog.warning("push 裁决缺 sync_seq（mutation \(result.mutationID)），按 0 记账")
                    }
                    try await store.markSynced(
                        mutationID: result.mutationID,
                        syncSeq: result.syncSeq ?? 0
                    )
                case .conflict:
                    // 实体级 LWW 服务端胜出：快照本地版本 → server_version 覆盖（§6.3）
                    guard let serverVersion = result.serverVersion else {
                        // 服务端未回 server_version，视为失败进死信
                        try await store.markFailed(mutationID: result.mutationID)
                        continue
                    }
                    if result.syncSeq == nil {
                        ClientLog.warning("push 冲突裁决缺 sync_seq（mutation \(result.mutationID)），按 0 记账")
                    }
                    try await store.resolveConflict(
                        mutationID: result.mutationID,
                        entityType: mutation.entityType,
                        entityID: mutation.entityID,
                        serverVersion: serverVersion,
                        syncSeq: result.syncSeq ?? 0
                    )
                case .error:
                    // 校验失败等：FAILED 死信，不阻塞本批其他条目（§4.2）
                    try await store.markFailed(mutationID: result.mutationID, code: result.code, message: result.message)
                }
            }

            // 漏裁决兜底：本批未出现在 results 里的条目仍停在 PENDING 队首。
            // 同一批条目连续两轮都无进展 → 服务端不会再裁决它们，标 FAILED 出队。
            let missed = Set(batch.map(\.mutationID)).subtracting(adjudicated)
            if missed.isEmpty {
                stalledIDs = []
                stallRounds = 0
            } else if missed == stalledIDs {
                stallRounds += 1
                if stallRounds >= 2 {
                    ClientLog.warning("push 漏裁决兜底：\(missed.count) 条连续两轮无进展，标 FAILED（scope=\(scope.rawValue)）")
                    for mutationID in missed {
                        try await store.markFailed(mutationID: mutationID)
                    }
                    stalledIDs = []
                    stallRounds = 0
                }
            } else {
                stalledIDs = missed
                stallRounds = 1
            }
        }
    }

    // MARK: - 下行（§5）

    /// 增量拉取循环：has_more=true 时立即用 next_cursor 续拉（§5.2）。
    /// 游标过期（410 CURSOR_EXPIRED）时执行全量重建（§8.2）：
    /// 只重建远端缓存 → cursor 归 0 → 全量重拉，保留本地编辑、删除及死信。
    public func pullLoop(scope: SyncScope) async throws {
        var cursor = try await store.cursor(for: scope)
        do {
            try await pullAll(scope: scope, from: cursor)
        } catch SyncError.cursorExpired {
            // 全量重建（§8.2）
            try Task.checkCancellation()
            try await store.rebuildScope(scope)
            cursor = 0
            try await pullAll(scope: scope, from: cursor)
        }
    }

    private func pullAll(scope: SyncScope, from startCursor: Int64) async throws {
        var cursor = startCursor
        while true {
            try Task.checkCancellation()
            let page = try await api.pull(scope: scope, cursor: cursor, limit: pullPageSize)
            // 按 sync_seq 顺序应用，全部成功后才提交 cursor（单事务由 LocalStore 保证，§5.2）
            try Task.checkCancellation()
            let ordered = page.changes.sorted { $0.syncSeq < $1.syncSeq }
            try await store.applyChanges(ordered, nextCursor: page.nextCursor, scope: scope)
            cursor = page.nextCursor
            if !page.hasMore { return }
        }
    }
}
