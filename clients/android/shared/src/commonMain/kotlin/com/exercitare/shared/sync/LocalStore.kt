package com.exercitare.shared.sync

import com.exercitare.shared.model.PullChange
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonNull

/** 本地记录同步状态（协议 §9.2）。 */
enum class LocalSyncStatus { SYNCED, PENDING, FAILED }

internal fun canonicalEntityType(type: String): String = when (type) {
    "mistakes" -> "mistake"
    "tags" -> "tag"
    "review_plans" -> "review_plan"
    "review_logs" -> "review_log"
    "practice_sets" -> "practice_set"
    "practice_items" -> "practice_item"
    "practice_attempts" -> "practice_attempt"
    "generated_problems" -> "generated_problem"
    "subjects" -> "subject"
    "knowledge_points" -> "knowledge_point"
    "knowledge_edges" -> "knowledge_edge"
    "curricula" -> "curriculum"
    "kp_mappings" -> "kp_mapping"
    else -> type
}

internal fun entityTypeAliases(type: String): List<String> {
    val canonical = canonicalEntityType(type)
    return when (canonical) {
        "mistake", "tag", "review_plan", "review_log", "practice_set", "practice_item",
        "practice_attempt", "generated_problem", "subject", "knowledge_point", "knowledge_edge", "kp_mapping" ->
            listOf(canonical, "${canonical}s")
        "curriculum" -> listOf(canonical, "curricula")
        else -> listOf(type)
    }
}

/** 本地待上行的变更（PENDING 队列条目）。 */
data class PendingMutation(
    val mutationId: String,
    val entityType: String,
    val entityId: String,
    val op: String,
    val baseSeq: Long,
    val clientUpdatedAt: String,
    val payload: JsonObject? = null,
    val status: LocalSyncStatus = LocalSyncStatus.PENDING,
)

/** 死信（push 条目级 error）：code 为服务端错误码，旧数据为空。 */
data class DeadMutation(
    val scope: String,
    val entityType: String,
    val entityId: String,
    val op: String,
    val code: String,
)

/** 本地实体记录：payload=null 表示 tombstone（已软删）。 */
data class LocalEntity(
    val entityType: String,
    val entityId: String,
    val payload: JsonObject?,
    val syncSeq: Long,
    val status: LocalSyncStatus,
)

/**
 * 本地存储抽象——同步引擎只依赖本接口，便于测试与替换实现。
 *
 * 生产实现：SQLDelight（db/SqlDelightLocalStore.kt，KMP 双端共用 .sq schema；
 * desktop=sqlite-jdbc，android=android-driver）。InMemoryLocalStore 保留给单测与 UI 预览。
 *
 * 协议语义：
 * - 每 scope 独立 cursor（协议 §2，sync_state 表）
 * - applyChanges 必须单事务：全部变更按 sync_seq 顺序落库成功后才提交 cursor（§5.2）
 * - 本地编辑把实体置 PENDING 并刷新 client_updated_at（§9.2）
 * - 冲突覆盖前保留快照 7 天（§6.3，local_snapshots 表）
 */
interface LocalStore {
    suspend fun getCursor(scope: String): Long
    suspend fun setCursor(scope: String, cursor: Long)

    /** PENDING 变更按入队顺序返回（同实体按时间序，协议 §4.1），最多 limit 条。 */
    suspend fun pendingMutations(scope: String, limit: Int): List<PendingMutation>

    /** push 结果 applied/duplicate：标记 SYNCED 并从 PENDING 队列移除。 */
    suspend fun markSynced(scope: String, mutationId: String, entityId: String, syncSeq: Long)

    /** push 结果 error：标记 FAILED（死信，UI 角标，不阻塞后续，§9.2）。 */
    suspend fun markFailed(scope: String, mutationId: String, code: String = "")

    /** Snapshot the displaced edit, acknowledge only mutationId, retain/rebase remaining overlays.
     * Without mutationId, compatibility callers adjudicate the oldest pending edit. */
    suspend fun applyConflict(
        scope: String,
        entityType: String,
        entityId: String,
        localPayload: JsonObject?,
        serverVersion: JsonObject,
        syncSeq: Long,
        mutationId: String? = null,
    )

    /** 重复创建：移除候选及其队列，保留服务端返回的既有实体。 */
    suspend fun applyDuplicate(
        scope: String,
        entityType: String,
        discardedEntityId: String,
        existingEntityId: String,
        serverVersion: JsonObject,
        syncSeq: Long,
    )

    /** 下行变更按 sync_seq 顺序应用（单事务语义），成功后由 SyncEngine 提交 cursor。 */
    suspend fun applyChanges(scope: String, changes: List<PullChange>)

    /** 读取本地实体（冲突裁决时需要本地 payload 存快照）。 */
    suspend fun getEntity(scope: String, entityId: String, entityType: String? = null): LocalEntity?

    /** Destructive scope reset for logout callers, including pending and dead mutations. */
    suspend fun clearScope(scope: String)

    /** Reset remote cache/cursor without discarding local overlays or recovery queues. */
    suspend fun rebuildScope(scope: String)
}

/** 内存实现：单测与 UI 预览用；不具备持久化，重启即丢。 */
class InMemoryLocalStore : LocalStore {
    private val cursors = mutableMapOf<String, Long>()
    private val queues = mutableMapOf<String, MutableList<PendingMutation>>()
    private val entities = mutableMapOf<String, MutableMap<Pair<String, String>, LocalEntity>>()
    /** 冲突快照（§6.3），内存实现不做过期清理 */
    val snapshots = mutableListOf<Pair<String, LocalEntity>>()

    /** 测试辅助：本地新建/编辑实体 → PENDING（协议 §9.2）。 */
    fun enqueueLocalChange(scope: String, mutation: PendingMutation) {
        val queue = queues.getOrPut(scope) { mutableListOf() }
        queue.removeAll { it.mutationId == mutation.mutationId }
        queue.add(mutation.copy(status = LocalSyncStatus.PENDING,
            payload = if (mutation.op == "delete") null else mutation.payload))
        val key = canonicalEntityType(mutation.entityType) to mutation.entityId
        val table = entities.getOrPut(scope) { mutableMapOf() }
        if (mutation.op == "delete") {
            table.remove(key)
        } else {
            table[key] = LocalEntity(key.first, mutation.entityId, mutation.payload,
                maxOf(mutation.baseSeq, table[key]?.syncSeq ?: 0), LocalSyncStatus.PENDING)
        }
    }

    fun entity(scope: String, entityId: String): LocalEntity? = entities[scope]?.values?.firstOrNull { it.entityId == entityId }

    override suspend fun getCursor(scope: String): Long = cursors[scope] ?: 0

    override suspend fun setCursor(scope: String, cursor: Long) {
        cursors[scope] = cursor
    }

    override suspend fun pendingMutations(scope: String, limit: Int): List<PendingMutation> =
        queues[scope].orEmpty().filter { it.status == LocalSyncStatus.PENDING }.take(limit)

    override suspend fun markSynced(scope: String, mutationId: String, entityId: String, syncSeq: Long) {
        val mutation = queues[scope]?.firstOrNull { it.mutationId == mutationId } ?: return
        queues[scope]?.removeAll { it.mutationId == mutationId }
        refreshOverlay(scope, mutation.entityType, mutation.entityId, syncSeq)
    }

    override suspend fun markFailed(scope: String, mutationId: String, code: String) {
        queues[scope]?.replaceAll { if (it.mutationId == mutationId) it.copy(status = LocalSyncStatus.FAILED) else it }
        val mutation = queues[scope]?.firstOrNull { it.mutationId == mutationId } ?: return
        refreshOverlay(scope, mutation.entityType, mutation.entityId, mutation.baseSeq)
    }

    override suspend fun applyConflict(
        scope: String,
        entityType: String,
        entityId: String,
        localPayload: JsonObject?,
        serverVersion: JsonObject,
        syncSeq: Long,
        mutationId: String?,
    ) {
        val key = canonicalEntityType(entityType) to entityId
        val table = entities.getOrPut(scope) { mutableMapOf() }
        val local = table[key]
        val queue = entityMutations(scope, entityType, entityId)
        val adjudicated = queue.firstOrNull { if (mutationId == null) it.status == LocalSyncStatus.PENDING else it.mutationId == mutationId }
        val remaining = queue.filter { it.mutationId != adjudicated?.mutationId }
        val replace = local == null || syncSeq >= local.syncSeq || local.status != LocalSyncStatus.SYNCED
        val displaced = if (remaining.isNotEmpty() || !replace) adjudicated?.payload else local?.payload
        val seq = maxOf(syncSeq, local?.syncSeq ?: 0)
        displaced?.let { snapshots.add(scope to LocalEntity(entityType, entityId, it, seq, local?.status ?: LocalSyncStatus.PENDING)) }
        queues[scope]?.removeAll { it.mutationId == adjudicated?.mutationId }
        if (remaining.isNotEmpty()) {
            refreshOverlay(scope, entityType, entityId, seq)
        } else if (replace && serverVersion["deleted_at"] != null && serverVersion["deleted_at"] != JsonNull) {
            table.remove(key)
        } else if (replace) {
            table[key] = LocalEntity(key.first, entityId, serverVersion, seq, LocalSyncStatus.SYNCED)
        }
    }

    override suspend fun applyDuplicate(
        scope: String,
        entityType: String,
        discardedEntityId: String,
        existingEntityId: String,
        serverVersion: JsonObject,
        syncSeq: Long,
    ) {
        queues[scope]?.removeAll {
            canonicalEntityType(it.entityType) == canonicalEntityType(entityType) && it.entityId == discardedEntityId
        }
        val table = entities.getOrPut(scope) { mutableMapOf() }
        table.remove(canonicalEntityType(entityType) to discardedEntityId)
        val key = canonicalEntityType(entityType) to existingEntityId
        val local = table[key]
        val queue = entityMutations(scope, entityType, existingEntityId)
        val seq = maxOf(syncSeq, local?.syncSeq ?: 0)
        if (queue.isNotEmpty()) {
            refreshOverlay(scope, entityType, existingEntityId, seq)
        } else {
            table[key] = LocalEntity(key.first, existingEntityId, serverVersion, seq, LocalSyncStatus.SYNCED)
        }
    }

    override suspend fun applyChanges(scope: String, changes: List<PullChange>) {
        // 拷贝-on-写模拟单事务：任一变更失败则整体不落（内存实现不会失败，语义保持）
        val table = entities.getOrPut(scope) { mutableMapOf() }.toMutableMap()
        for (c in changes.sortedBy { it.syncSeq }) {
            val key = canonicalEntityType(c.entityType) to c.entityId
            val local = table[key]
            if (entityMutations(scope, c.entityType, c.entityId).isNotEmpty() ||
                (local != null && local.status != LocalSyncStatus.SYNCED)) {
                refreshOverlay(scope, c.entityType, c.entityId, c.syncSeq, preserveStatus = true)
                entities[scope]?.get(key)?.let { table[key] = it }
                continue
            }
            if (local != null && local.syncSeq > c.syncSeq) continue
            when (c.op) {
                "delete" -> table.remove(key)
                else -> table[key] =
                    LocalEntity(key.first, c.entityId, c.payload, c.syncSeq, LocalSyncStatus.SYNCED)
            }
        }
        entities[scope] = table
    }

    override suspend fun getEntity(scope: String, entityId: String, entityType: String?): LocalEntity? =
        if (entityType == null) entity(scope, entityId) else entities[scope]?.get(canonicalEntityType(entityType) to entityId)

    private fun entityMutations(scope: String, type: String, id: String) =
        queues[scope].orEmpty().filter { canonicalEntityType(it.entityType) == canonicalEntityType(type) && it.entityId == id }

    private fun refreshOverlay(scope: String, type: String, id: String, syncSeq: Long, preserveStatus: Boolean = false) {
        val key = canonicalEntityType(type) to id
        val local = entities[scope]?.get(key)
        val seq = maxOf(syncSeq, local?.syncSeq ?: 0)
        queues[scope]?.replaceAll {
            if (canonicalEntityType(it.entityType) == canonicalEntityType(type) && it.entityId == id)
                it.copy(baseSeq = maxOf(it.baseSeq, seq)) else it
        }
        val queue = entityMutations(scope, type, id)
        val status = when {
            queue.any { it.status == LocalSyncStatus.PENDING } -> LocalSyncStatus.PENDING
            queue.isNotEmpty() -> LocalSyncStatus.FAILED
            else -> if (preserveStatus && local != null) local.status else LocalSyncStatus.SYNCED
        }
        local?.let { entities[scope]!![key] = it.copy(syncSeq = seq, status = status) }
    }

    override suspend fun rebuildScope(scope: String) {
        entities[scope]?.entries?.removeAll { (key, value) ->
            value.status == LocalSyncStatus.SYNCED && entityMutations(scope, key.first, key.second).isEmpty()
        }
        cursors[scope] = 0
    }

    override suspend fun clearScope(scope: String) {
        entities.remove(scope)
        queues.remove(scope)
        cursors.remove(scope)
    }
}
