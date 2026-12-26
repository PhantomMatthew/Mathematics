import Foundation
import Testing
@testable import ExercitareClientCore

/// SyncEngine 主路径测试：内存 LocalStore + 桩 SyncAPI。
/// 验证 SYNC_PROTOCOL.md 的客户端侧关键行为：
/// 游标推进（§5.2）、push 逐条裁决（§4.2）、冲突快照+覆盖（§6.3）、
/// CURSOR_EXPIRED 全量重建（§8.2）、失败条目死信不阻塞（§9.2）。
struct SyncEngineTests {

    // MARK: - 内存 LocalStore

    actor InMemoryLocalStore: LocalStore {
        struct AppliedBatch: Equatable {
            let changes: [PullChange]
            let nextCursor: Int64
        }

        struct ConflictRecord: Equatable {
            let mutationID: UUID
            let entityType: String
            let entityID: UUID
            let serverVersion: JSONValue
            let syncSeq: Int64
        }

        struct EntityKey: Hashable {
            let scope: SyncScope
            let type: String
            let id: String

            init(scope: SyncScope, type: String, id: String) {
                self.scope = scope
                self.type = GRDBLocalStore.EntityTable(entityType: type)?.rawValue ?? type
                self.id = id
            }
        }

        struct Entity: Equatable {
            let payload: JSONValue
            var syncSeq: Int64
            var status: String
        }

        private(set) var entities: [EntityKey: Entity] = [:]
        private(set) var snapshots: [EntityKey: [JSONValue]] = [:]
        private(set) var cursors: [SyncScope: Int64] = [:]
        private var queue: [SyncScope: [Mutation]] = [:]
        private(set) var synced: [UUID: Int64] = [:]
        private(set) var failed: Set<UUID> = []
        private(set) var conflicts: [ConflictRecord] = []
        private(set) var appliedBatches: [AppliedBatch] = []
        private(set) var clearedScopes: [SyncScope] = []

        /// 测试辅助：直接往 PENDING 队列塞数据
        func enqueue(_ mutations: [Mutation], scope: SyncScope) {
            for mutation in mutations {
                failed.remove(mutation.mutationID)
                queue[scope, default: []].removeAll { $0.mutationID == mutation.mutationID }
                queue[scope, default: []].append(mutation)
                let key = EntityKey(scope: scope, type: mutation.entityType, id: mutation.entityID.uuidString.lowercased())
                if mutation.op == .delete {
                    entities.removeValue(forKey: key)
                } else if let payload = mutation.payload {
                    entities[key] = Entity(payload: payload, syncSeq: max(entities[key]?.syncSeq ?? 0, mutation.baseSeq), status: "PENDING")
                }
            }
        }

        func cursor(for scope: SyncScope) async throws -> Int64 {
            cursors[scope] ?? 0
        }

        func setCursor(_ cursor: Int64, for scope: SyncScope) async throws {
            cursors[scope] = cursor
        }

        func pendingMutations(for scope: SyncScope, limit: Int) async throws -> [Mutation] {
            Array((queue[scope] ?? []).filter { !failed.contains($0.mutationID) }.prefix(limit))
        }

        func markSynced(mutationID: UUID, syncSeq: Int64) async throws {
            synced[mutationID] = syncSeq
            for (scope, mutations) in queue {
                guard let mutation = mutations.first(where: { $0.mutationID == mutationID }) else { continue }
                queue[scope] = mutations.filter { $0.mutationID != mutationID }
                failed.remove(mutationID)
                refresh(EntityKey(scope: scope, type: mutation.entityType, id: mutation.entityID.uuidString.lowercased()), syncSeq: syncSeq)
            }
        }

        func markFailed(mutationID: UUID) async throws {
            failed.insert(mutationID)
            for (scope, mutations) in queue {
                guard let mutation = mutations.first(where: { $0.mutationID == mutationID }) else { continue }
                refresh(EntityKey(scope: scope, type: mutation.entityType, id: mutation.entityID.uuidString.lowercased()), syncSeq: mutation.baseSeq)
            }
        }

        private func matching(_ key: EntityKey) -> [Mutation] {
            (queue[key.scope] ?? []).filter {
                EntityKey(scope: key.scope, type: $0.entityType, id: $0.entityID.uuidString.lowercased()) == key
            }
        }

        private func refresh(_ key: EntityKey, syncSeq: Int64, preserveStatus: Bool = false) {
            let seq = max(entities[key]?.syncSeq ?? 0, syncSeq)
            queue[key.scope] = queue[key.scope]?.map { mutation in
                var updated = mutation
                if EntityKey(scope: key.scope, type: mutation.entityType, id: mutation.entityID.uuidString.lowercased()) == key {
                    updated.baseSeq = max(mutation.baseSeq, seq)
                }
                return updated
            }
            let remaining = matching(key)
            if var entity = entities[key] {
                entity.syncSeq = seq
                if !(preserveStatus && remaining.isEmpty) {
                    entity.status = remaining.contains { !failed.contains($0.mutationID) } ? "PENDING" : remaining.isEmpty ? "SYNCED" : "FAILED"
                }
                entities[key] = entity
            }
        }

        func resolveConflict(
            mutationID: UUID,
            entityType: String,
            entityID: UUID,
            serverVersion: JSONValue,
            syncSeq: Int64
        ) async throws {
            conflicts.append(ConflictRecord(
                mutationID: mutationID, entityType: entityType,
                entityID: entityID, serverVersion: serverVersion, syncSeq: syncSeq
            ))
            for (scope, mutations) in queue {
                guard let mutation = mutations.first(where: { $0.mutationID == mutationID }) else { continue }
                let key = EntityKey(scope: scope, type: entityType, id: entityID.uuidString.lowercased())
                let remaining = matching(key).filter { $0.mutationID != mutationID }
                let currentSeq = entities[key]?.syncSeq ?? 0
                let replace = entities[key] == nil || syncSeq >= currentSeq || entities[key]?.status != "SYNCED"
                let displaced = remaining.isEmpty && replace ? entities[key]?.payload : mutation.payload
                if let displaced { snapshots[key, default: []].append(displaced) }
                try await markSynced(mutationID: mutationID, syncSeq: syncSeq)
                if remaining.isEmpty && replace {
                    if let deletedAt = serverVersion["deleted_at"], deletedAt != .null {
                        entities.removeValue(forKey: key)
                    } else {
                        entities[key] = Entity(payload: serverVersion, syncSeq: max(currentSeq, syncSeq), status: "SYNCED")
                    }
                }
                return
            }
            try await markSynced(mutationID: mutationID, syncSeq: syncSeq)
        }

        func resolveDuplicate(
            entityType: String,
            discardedEntityID: UUID,
            existingEntityID: UUID,
            serverVersion: JSONValue,
            syncSeq: Int64
        ) async throws {
            let discarded = EntityKey(scope: .userData, type: entityType, id: discardedEntityID.uuidString.lowercased())
            queue[.userData]?.removeAll {
                EntityKey(scope: .userData, type: $0.entityType, id: $0.entityID.uuidString.lowercased()) == discarded
            }
            entities.removeValue(forKey: discarded)
            let existing = EntityKey(scope: .userData, type: entityType, id: existingEntityID.uuidString.lowercased())
            if matching(existing).isEmpty {
                entities[existing] = Entity(payload: serverVersion,
                                            syncSeq: max(entities[existing]?.syncSeq ?? 0, syncSeq), status: "SYNCED")
            } else {
                refresh(existing, syncSeq: syncSeq)
            }
        }

        func applyChanges(_ changes: [PullChange], nextCursor: Int64, scope: SyncScope) async throws {
            appliedBatches.append(AppliedBatch(changes: changes, nextCursor: nextCursor))
            for change in changes.sorted(by: { $0.syncSeq < $1.syncSeq }) {
                let key = EntityKey(scope: scope, type: change.entityType, id: change.entityIDText)
                if !matching(key).isEmpty || (entities[key].map { $0.status != "SYNCED" } ?? false) {
                    refresh(key, syncSeq: change.syncSeq, preserveStatus: true)
                    continue
                }
                if (entities[key]?.syncSeq ?? 0) > change.syncSeq { continue }
                if change.op == .delete {
                    entities.removeValue(forKey: key)
                } else if let payload = change.payload {
                    entities[key] = Entity(payload: payload, syncSeq: change.syncSeq, status: "SYNCED")
                }
            }
            cursors[scope] = nextCursor
        }

        func clearScope(_ scope: SyncScope) async throws {
            failed.subtract((queue[scope] ?? []).map(\.mutationID))
            queue.removeValue(forKey: scope)
            entities = entities.filter { $0.key.scope != scope }
            cursors[scope] = 0
        }

        func rebuildScope(_ scope: SyncScope) async throws {
            clearedScopes.append(scope)
            entities = entities.filter { key, entity in
                key.scope != scope || entity.status != "SYNCED" || !matching(key).isEmpty
            }
            cursors[scope] = 0
        }

        func resetAll() async throws {
            cursors.removeAll()
            queue.removeAll()
            synced.removeAll()
            failed.removeAll()
            conflicts.removeAll()
            appliedBatches.removeAll()
            clearedScopes.removeAll()
            entities.removeAll()
            snapshots.removeAll()
        }
    }

    // MARK: - 桩 SyncAPI

    final class StubSyncAPI: SyncAPI, @unchecked Sendable {
        var pushHandler: (SyncScope, [Mutation]) async throws -> PushBatchResult = { scope, mutations in
            PushBatchResult(scope: scope, results: mutations.map {
                MutationResult(mutationID: $0.mutationID, status: .applied, entityID: $0.entityID, syncSeq: 1)
            })
        }
        var pullHandler: (SyncScope, Int64, Int) async throws -> PullPage = { scope, cursor, _ in
            PullPage(scope: scope, changes: [], nextCursor: cursor, hasMore: false)
        }

        private(set) var pullCalls: [(scope: SyncScope, cursor: Int64)] = []
        private(set) var pushCallCount = 0

        func push(scope: SyncScope, mutations: [Mutation]) async throws -> PushBatchResult {
            pushCallCount += 1
            return try await pushHandler(scope, mutations)
        }

        func pull(scope: SyncScope, cursor: Int64, limit: Int) async throws -> PullPage {
            pullCalls.append((scope, cursor))
            return try await pullHandler(scope, cursor, limit)
        }
    }

    private func makeMutation(entityType: String = "mistake") -> Mutation {
        Mutation(entityType: entityType, entityID: UUID(), op: .create, payload: .object([:]))
    }

    actor ResponseGate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var isOpen = false

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func open() {
            isOpen = true
            continuation?.resume()
            continuation = nil
        }
    }

    @Test("memory in-flight conflict retains later edit/delete", arguments: [false, true])
    func inFlightConflictRetainsOverlay(delete: Bool) async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let started = ResponseGate(), release = ResponseGate()
        let id = UUID()
        let sent = Mutation(entityType: "mistake", entityID: id, op: .update, payload: .object(["source": .string("sent")]))
        let newer = Mutation(entityType: "mistake", entityID: id, op: delete ? .delete : .update,
                             payload: delete ? nil : .object(["source": .string("new")]))
        await store.enqueue([sent], scope: .userData)
        api.pushHandler = { scope, batch in
            let mutation = try #require(batch.first)
            if mutation.mutationID == sent.mutationID {
                await started.open()
                await release.wait()
                return PushBatchResult(scope: scope, results: [
                    MutationResult(mutationID: sent.mutationID, status: .conflict, entityID: id, syncSeq: 20,
                                   serverVersion: .object(["source": .string("server")])),
                ])
            }
            #expect(mutation.mutationID == newer.mutationID)
            #expect(mutation.baseSeq == 20)
            let key = InMemoryLocalStore.EntityKey(scope: .userData, type: "mistake", id: id.uuidString.lowercased())
            #expect(await store.entities[key]?.payload == newer.payload)
            return PushBatchResult(scope: scope, results: [
                MutationResult(mutationID: newer.mutationID, status: .applied, entityID: id, syncSeq: 21),
            ])
        }
        let engine = SyncEngine(store: store, api: api)
        let sync = Task { try await engine.pushPending(scope: .userData) }
        await started.wait()
        await store.enqueue([newer], scope: .userData)
        await release.open()
        try await sync.value
        let key = InMemoryLocalStore.EntityKey(scope: .userData, type: "mistake", id: id.uuidString.lowercased())
        #expect(await store.snapshots[key] == [sent.payload!])
        #expect(api.pushCallCount == 2)
    }

    @Test("memory in-flight pull/rebuild retains pending/dead overlays", arguments: [false, true])
    func inFlightPullPreservesOverlays(expires: Bool) async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let started = ResponseGate(), release = ResponseGate()
        let edit = makeMutation()
        let deleted = Mutation(entityType: "mistake", entityID: UUID(), op: .delete)
        let deadDelete = Mutation(entityType: "mistake", entityID: UUID(), op: .delete)
        let failed = makeMutation()
        await store.enqueue([failed], scope: .userData)
        try await store.markFailed(mutationID: failed.mutationID)
        try await store.setCursor(10, for: .userData)
        api.pullHandler = { scope, cursor, _ in
            if cursor == 10 {
                await started.open()
                await release.wait()
                if expires { throw SyncError.cursorExpired(minAvailableSeq: 20) }
            }
            return PullPage(scope: scope, changes: [edit, deleted, deadDelete, failed].map {
                PullChange(syncSeq: 30, entityType: "mistakes", entityID: $0.entityID, op: .upsert,
                           payload: .object(["source": .string("server")]))
            }, nextCursor: 30, hasMore: false)
        }
        let engine = SyncEngine(store: store, api: api)
        let sync = Task { try await engine.pullLoop(scope: .userData) }
        await started.wait()
        await store.enqueue([edit, deleted, deadDelete], scope: .userData)
        try await store.markFailed(mutationID: deadDelete.mutationID)
        await release.open()
        try await sync.value
        #expect(api.pullCalls.map(\.cursor) == (expires ? [10, 0] : [10]))
        let entities = await store.entities
        #expect(entities.count == 2)
        #expect(Set(entities.values.map(\.status)) == Set(["PENDING", "FAILED"]))
        #expect(entities.values.allSatisfy { $0.syncSeq == 30 })
        let pending = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(pending.count == 2)
        #expect(pending.allSatisfy { $0.baseSeq == 30 })
        #expect(await store.failed == Set([failed.mutationID, deadDelete.mutationID]))
    }

    // MARK: - 用例

    @Test("pull：多页拉取按序推进游标直到 has_more=false（§5.2）")
    func pullAdvancesCursorAcrossPages() async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        api.pullHandler = { scope, cursor, _ in
            switch cursor {
            case 0:
                return PullPage(scope: scope, changes: [
                    PullChange(syncSeq: 2, entityType: "mistake", entityID: UUID(), op: .upsert),
                    PullChange(syncSeq: 1, entityType: "mistake", entityID: UUID(), op: .upsert),
                ], nextCursor: 2, hasMore: true)
            case 2:
                return PullPage(scope: scope, changes: [
                    PullChange(syncSeq: 3, entityType: "mistake", entityID: UUID(), op: .delete),
                ], nextCursor: 3, hasMore: false)
            default:
                Issue.record("意外游标 \(cursor)")
                return PullPage(scope: scope, changes: [], nextCursor: cursor, hasMore: false)
            }
        }

        try await engine.syncScope(.userData)

        #expect(api.pullCalls.map(\.cursor) == [0, 2], "has_more 时应立即用 next_cursor 续拉")
        let finalCursor = try await store.cursor(for: .userData)
        #expect(finalCursor == 3)

        let batches = await store.appliedBatches
        #expect(batches.count == 2)
        // 第一页内的变更必须按 sync_seq 升序应用（§5.2）
        #expect(batches[0].changes.map(\.syncSeq) == [1, 2])
        #expect(batches[1].changes.map(\.syncSeq) == [3])
    }

    @Test("push：applied/duplicate 标 SYNCED，error 进死信不阻塞，conflict 快照+覆盖（§4.2/§6.3/§9.2）")
    func pushItemLevelVerdicts() async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        let applied = makeMutation()
        let duplicate = makeMutation()
        let conflicted = makeMutation()
        let errored = makeMutation()
        await store.enqueue([applied, duplicate, conflicted, errored], scope: .userData)

        let serverVersion: JSONValue = .object(["content": .object(["stem_text": .string("服务端版本")])])
        api.pushHandler = { scope, _ in
            PushBatchResult(scope: scope, results: [
                MutationResult(mutationID: applied.mutationID, status: .applied, entityID: applied.entityID, syncSeq: 101),
                MutationResult(mutationID: duplicate.mutationID, status: .duplicate, entityID: duplicate.entityID, syncSeq: 100),
                MutationResult(mutationID: conflicted.mutationID, status: .conflict,
                               entityID: conflicted.entityID, syncSeq: 102, serverVersion: serverVersion),
                MutationResult(mutationID: errored.mutationID, status: .error, code: "VALIDATION_FAILED", message: "too long"),
            ])
        }

        try await engine.syncScope(.userData)

        let synced = await store.synced
        #expect(synced[applied.mutationID] == 101)
        #expect(synced[duplicate.mutationID] == 100, "duplicate 幂等命中与 applied 同等对待")
        #expect(synced[conflicted.mutationID] == 102, "冲突解决后应标记 SYNCED")

        let conflicts = await store.conflicts
        #expect(conflicts.count == 1)
        #expect(conflicts[0].serverVersion == serverVersion, "应使用 server_version 覆盖本地")
        #expect(conflicts[0].entityType == "mistake")

        let failed = await store.failed
        #expect(failed.contains(errored.mutationID), "error 条目应标 FAILED 进死信")
        #expect(api.pushCallCount == 1, "失败条目不阻塞同批其余条目，单批一次请求内完成裁决")

        let remaining = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(remaining.isEmpty, "全部裁决完成后 PENDING 队列应清空")
    }

    @Test("push：重复文本创建删除候选及其队列，保留既有错题")
    func pushDuplicateCreate() async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)
        let create = makeMutation()
        let later = Mutation(entityType: "mistake", entityID: create.entityID, op: .update, payload: .object([:]))
        let existingID = UUID()
        await store.enqueue([create, later], scope: .userData)
        let serverVersion: JSONValue = .object([
            "id": .string(existingID.uuidString.lowercased()), "source": .string("server"),
        ])
        api.pushHandler = { scope, _ in
            PushBatchResult(scope: scope, results: [
                MutationResult(mutationID: create.mutationID, status: .duplicate, entityID: existingID,
                               syncSeq: 8, serverVersion: serverVersion, code: "DUPLICATE_MISTAKE"),
            ])
        }

        try await engine.pushPending(scope: .userData)

        let candidateKey = InMemoryLocalStore.EntityKey(scope: .userData, type: "mistake", id: create.entityID.uuidString.lowercased())
        let existingKey = InMemoryLocalStore.EntityKey(scope: .userData, type: "mistake", id: existingID.uuidString.lowercased())
        let entities = await store.entities
        #expect(entities[candidateKey] == nil)
        #expect(entities[existingKey]?.payload == serverVersion)
        let remaining = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(remaining.isEmpty)
        #expect(api.pushCallCount == 1)
    }

    @Test("CURSOR_EXPIRED：清空 scope → 游标归 0 → 全量重拉（§8.2）")
    func cursorExpiredTriggersFullRebuild() async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        try await store.setCursor(500, for: .reviewData)
        api.pullHandler = { scope, cursor, _ in
            if cursor == 500 {
                throw SyncError.cursorExpired(minAvailableSeq: 88420)
            }
            // 全量重拉：从 0 开始一页到位
            return PullPage(scope: scope, changes: [
                PullChange(syncSeq: 88421, entityType: "review_plans", entityID: UUID(), op: .upsert),
            ], nextCursor: 88421, hasMore: false)
        }

        try await engine.syncScope(.reviewData)

        #expect(api.pullCalls.map(\.cursor) == [500, 0], "过期后应从 0 全量重拉")
        let cleared = await store.clearedScopes
        #expect(cleared == [.reviewData], "重建前应先清空该 scope 本地数据")
        let finalCursor = try await store.cursor(for: .reviewData)
        #expect(finalCursor == 88421)
    }

    @Test("catalog 域仅下行，不触发 push（§7）")
    func catalogIsPullOnly() async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)
        await store.enqueue([makeMutation(entityType: "knowledge_points")], scope: .catalog)

        try await engine.syncScope(.catalog)

        #expect(api.pushCallCount == 0, "catalog 仅下行，不应 push")
        #expect(api.pullCalls.count == 1)
    }

    @Test("syncAll：catalog 先行（§8.1）；单 scope 失败不中断其余 scope，错误聚合抛出")
    func syncAllCatalogFirstAndIsolatesScopeFailure() async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        api.pullHandler = { scope, cursor, _ in
            if scope == .reviewData {
                throw SyncError.serverError(status: 503)
            }
            return PullPage(scope: scope, changes: [], nextCursor: cursor, hasMore: false)
        }

        do {
            try await engine.syncAll()
            Issue.record("reviewData 失败应聚合抛出")
        } catch let error as SyncAllError {
            #expect(error.failures.count == 1)
            #expect(error.failures[0].scope == .reviewData)
        }

        #expect(api.pullCalls.first?.scope == .catalog, "catalog 应最先同步（§8.1）")
        let pulledScopes = Set(api.pullCalls.map(\.scope))
        #expect(pulledScopes.contains(.userData), "reviewData 失败不应中断 userData")
        #expect(pulledScopes.contains(.practiceData))
    }

    @Test("push 漏裁决兜底：条目连续两轮无裁决结果 → 标 FAILED 出队，不死循环")
    func pushStallFallbackMarksFailedAfterTwoRounds() async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        let stuck = makeMutation()
        await store.enqueue([stuck], scope: .userData)
        // 服务端不回该条目的裁决结果（results 为空）
        api.pushHandler = { scope, _ in PushBatchResult(scope: scope, results: []) }

        try await engine.pushPending(scope: .userData)

        let failed = await store.failed
        #expect(failed.contains(stuck.mutationID), "连续两轮无进展应标 FAILED 进死信")
        let remaining = try await store.pendingMutations(for: .userData, limit: 10)
        #expect(remaining.isEmpty, "兜底后队列应清空，不再死循环")
        #expect(api.pushCallCount == 2, "第 1 轮登记停滞，第 2 轮确认后兜底")
    }

    @Test("push 裁决缺 sync_seq：仍标 SYNCED（按 0 记账）不阻塞（§10 宽松）")
    func pushVerdictMissingSyncSeqStillSynced() async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)

        let mutation = makeMutation()
        await store.enqueue([mutation], scope: .userData)
        api.pushHandler = { scope, mutations in
            PushBatchResult(scope: scope, results: mutations.map {
                MutationResult(mutationID: $0.mutationID, status: .applied, entityID: $0.entityID, syncSeq: nil)
            })
        }

        try await engine.pushPending(scope: .userData)

        let synced = await store.synced
        #expect(synced[mutation.mutationID] == 0, "缺 sync_seq 按 0 记账并记日志")
    }

    @Test("取消后，迟到的远端响应不得写入本地库")
    func cancelledPullDoesNotApplyLateResponse() async throws {
        let store = InMemoryLocalStore()
        let api = StubSyncAPI()
        let engine = SyncEngine(store: store, api: api)
        let started = ResponseGate()
        let release = ResponseGate()
        api.pullHandler = { scope, cursor, _ in
            await started.open()
            await release.wait()
            return PullPage(scope: scope, changes: [
                PullChange(syncSeq: 1, entityType: "mistake", entityID: UUID(), op: .upsert),
            ], nextCursor: cursor + 1, hasMore: false)
        }
        let task = Task { try await engine.pullLoop(scope: .userData) }
        await started.wait()

        task.cancel()
        await release.open()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
        let batches = await store.appliedBatches
        #expect(batches.isEmpty)
        #expect(try await store.cursor(for: .userData) == 0)
    }
}
