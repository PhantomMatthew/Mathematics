package com.exercitare.shared.sync

import com.exercitare.shared.model.Mutation
import com.exercitare.shared.model.MutationStatus
import com.exercitare.shared.model.SyncScopes
import com.exercitare.shared.net.CursorExpiredException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * 同步引擎（SYNC_PROTOCOL.md §9 客户端状态机）。
 *
 * 每 scope：pushPending → pullLoop（游标失效则重建）。
 * 触发时机（App 启动 / 前台切回 / 变更后 30s 防抖）由 SyncScheduler 落地；
 * 系统后台任务：androidApp=WorkManager，desktopApp=协程定时器（§9.1）。
 */
class SyncEngine(
    private val api: SyncApi,
    private val store: LocalStore,
    private val pushBatchSize: Int = 200, // 协议 §4.1 硬上限
    private val pullPageSize: Int = 500,  // 协议 §5 单页上限
) {

    suspend fun syncAll() {
        for (scope in SyncScopes.ALL) syncScope(scope)
    }

    suspend fun syncScope(scope: String) {
        pushPending(scope)
        pullLoop(scope)
    }

    /** 上行：分批推送，逐条裁决（§4）；失败条目不阻塞后续。 */
    suspend fun pushPending(scope: String) {
        while (true) {
            val batch = store.pendingMutations(scope, pushBatchSize)
            if (batch.isEmpty()) return
            val resp = api.push(scope, batch.map { it.toWire() })
            currentCoroutineContext().ensureActive()
            for (r in resp.results) {
                val mutation = batch.firstOrNull { it.mutationId == r.mutationId } ?: continue
                if (r.status == MutationStatus.DUPLICATE && r.code == "DUPLICATE_MISTAKE") {
                    val serverVersion = r.serverVersion
                    if (scope != SyncScopes.USER_DATA || mutation.entityType != "mistake" ||
                        r.entityId.isBlank() || serverVersion == null
                    ) {
                        store.markFailed(scope, r.mutationId, "DUPLICATE_WITHOUT_SERVER_VERSION")
                    } else {
                        store.applyDuplicate(
                            scope = scope,
                            entityType = mutation.entityType,
                            discardedEntityId = mutation.entityId,
                            existingEntityId = r.entityId,
                            serverVersion = serverVersion,
                            syncSeq = r.syncSeq,
                        )
                    }
                    continue
                }
                when (r.status) {
                    MutationStatus.APPLIED, MutationStatus.DUPLICATE ->
                        store.markSynced(scope, r.mutationId, r.entityId, r.syncSeq)
                    MutationStatus.CONFLICT -> {
                        // §6.3：快照本地版本 → server_version 覆盖 → 置 SYNCED
                        if (r.serverVersion != null) {
                            store.applyConflict(
                                scope = scope,
                                entityType = mutation.entityType,
                                entityId = mutation.entityId,
                                localPayload = mutation.payload,
                                serverVersion = r.serverVersion,
                                syncSeq = r.syncSeq,
                                mutationId = mutation.mutationId,
                            )
                        } else store.markFailed(scope, r.mutationId, r.code)
                    }
                    else -> store.markFailed(scope, r.mutationId, r.code) // error → 死信，不阻塞
                }
            }
        }
    }

    /**
     * 下行：按 sync_seq 顺序应用，全部成功后才提交 cursor（§5.2）；
     * has_more 时立即续拉；410 CURSOR_EXPIRED 时按 §8.2 重建
     * 本地待上传/死信及删除覆盖层保留，只重建远端缓存并从 0 拉取。
     * catalog 是独立 scope：重建 catalog 自身时还要清 ETag，
     * 否则 version=0 带旧 If-None-Match 会误中 304（空目录当最新）。
     */
    suspend fun pullLoop(scope: String) {
        var cursor = store.getCursor(scope)
        while (true) {
            val resp = try {
                api.pull(scope, cursor, pullPageSize)
            } catch (e: CursorExpiredException) {
                currentCoroutineContext().ensureActive()
                store.rebuildScope(scope)
                store.setCursor(scope, 0)
                if (scope == SyncScopes.CATALOG) api.clearCatalogEtag()
                cursor = 0
                api.pull(scope, 0, pullPageSize)
            }
            currentCoroutineContext().ensureActive()
            store.applyChanges(scope, resp.changes)
            cursor = resp.nextCursor
            store.setCursor(scope, cursor)
            if (!resp.hasMore) return
        }
    }

    private fun PendingMutation.toWire() = Mutation(
        mutationId = mutationId,
        entityType = entityType,
        entityId = entityId,
        op = op,
        baseSeq = baseSeq,
        clientUpdatedAt = clientUpdatedAt,
        payload = payload,
    )
}
