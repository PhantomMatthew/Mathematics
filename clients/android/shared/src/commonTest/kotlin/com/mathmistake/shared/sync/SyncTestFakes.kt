package com.mathmistake.shared.sync

import com.mathmistake.shared.model.Mutation
import com.mathmistake.shared.model.MutationResult
import com.mathmistake.shared.model.MutationStatus
import com.mathmistake.shared.model.PullChange
import com.mathmistake.shared.model.PullResponse
import com.mathmistake.shared.model.PushResponse
import com.mathmistake.shared.model.SyncOps
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

internal typealias PullHandler = suspend (scope: String, cursor: Long) -> PullResponse

/** 内存 Fake：脚本化 push/pull 响应。 */
internal class FakeSyncApi : SyncApi {
    val pushedBatches = mutableListOf<List<Mutation>>()
    val pullCalls = mutableListOf<Pair<String, Long>>()

    var pushResponse: PushResponse? = null
    var pushHandler: (suspend (String, List<Mutation>) -> PushResponse)? = null
    val pullScript = ArrayDeque<PullHandler>()

    /** clearCatalogEtag 调用次数（catalog 410 重建应 +1，其他 scope 不应触发）。 */
    var clearCatalogEtagCalls = 0

    override suspend fun push(scope: String, mutations: List<Mutation>): PushResponse {
        pushedBatches.add(mutations)
        pushHandler?.let { return it(scope, mutations) }
        return pushResponse ?: PushResponse(scope, mutations.map {
            MutationResult(mutationId = it.mutationId, status = MutationStatus.APPLIED, entityId = it.entityId, syncSeq = 1)
        })
    }

    override suspend fun pull(scope: String, cursor: Long, limit: Int): PullResponse {
        pullCalls.add(scope to cursor)
        val next: PullHandler = pullScript.removeFirstOrNull()
            ?: { s, c -> PullResponse(scope = s, changes = emptyList(), nextCursor = c, hasMore = false) }
        return next(scope, cursor)
    }

    override suspend fun clearCatalogEtag() {
        clearCatalogEtagCalls++
    }
}

internal fun pullChange(seq: Long, entityId: String, op: String = SyncOps.UPSERT, entityType: String = "mistake") =
    PullChange(syncSeq = seq, entityType = entityType, entityId = entityId, op = op,
        payload = if (op == SyncOps.DELETE) null else JsonObject(mapOf("id" to JsonPrimitive(entityId))))

internal fun pendingMutation(id: String, entityId: String, op: String = SyncOps.CREATE) = PendingMutation(
    mutationId = id, entityType = "mistake", entityId = entityId,
    op = op, baseSeq = 0, clientUpdatedAt = "2026-10-09T08:00:00Z",
    payload = if (op == SyncOps.DELETE) null else JsonObject(mapOf("id" to JsonPrimitive(entityId))),
)
