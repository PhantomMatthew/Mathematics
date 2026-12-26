package com.exercitare.shared.db

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import com.exercitare.shared.model.Curriculum
import com.exercitare.shared.model.KnowledgeEdge
import com.exercitare.shared.model.KpMapping
import com.exercitare.shared.model.KnowledgePoint
import com.exercitare.shared.model.Mistake
import com.exercitare.shared.model.MistakeContent
import com.exercitare.shared.model.PullChange
import com.exercitare.shared.model.ReviewLog
import com.exercitare.shared.model.ReviewPlan
import com.exercitare.shared.model.Subject
import com.exercitare.shared.model.SyncOps
import com.exercitare.shared.model.SyncScopes
import com.exercitare.shared.model.Tag
import com.exercitare.shared.model.TodayItem
import com.exercitare.shared.review.Grade
import com.exercitare.shared.review.Mastery
import com.exercitare.shared.review.ReviewEngine
import com.exercitare.shared.review.ReviewState
import com.exercitare.shared.sync.DeadMutation
import com.exercitare.shared.sync.LocalEntity
import com.exercitare.shared.sync.LocalStore
import com.exercitare.shared.sync.LocalSyncStatus
import com.exercitare.shared.sync.PendingMutation
import com.exercitare.shared.sync.canonicalEntityType
import com.exercitare.shared.sync.entityTypeAliases
import com.exercitare.shared.time.UtcTime
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlin.random.Random

/** expect：desktop 用 sqlite-jdbc，android 用 android-driver（见各平台 actual）。 */
expect fun createSyncDriver(dbName: String = "exercitare-sync.db"): SqlDriver

fun createSyncDatabase(dbName: String = "exercitare-sync.db"): SyncDatabase =
    SyncDatabase(createSyncDriver(dbName))

/** 冲突快照保留窗口（协议 §6.3：7 天）。 */
private const val SNAPSHOT_TTL_SEC = 7L * 24 * 3600

private data class EntityRow(
    val id: String,
    val payload: String,
    val syncSeq: Long,
    val syncStatus: String,
)

/** 同步域各实体表的统一操作面（14 张表同构：id + 全量 JSON payload + sync_seq + sync_status）。 */
private class EntityTable(
    val upsert: (id: String, payload: String, syncSeq: Long, syncStatus: String, localUpdatedAt: String) -> Unit,
    val byId: (String) -> EntityRow?,
    val delete: (String) -> Unit,
    val markSynced: (id: String, syncSeq: Long) -> Unit,
    val markFailed: (String) -> Unit,
    val clear: () -> Unit,
)

/**
 * SQLDelight 实现的本地库（生产 SSOT，协议 §1）。
 *
 * 协议语义落点：
 * - 每 scope 独立 cursor（sync_state 表，§2）
 * - push 裁决（applied/duplicate → SYNCED；error → 死信 DEAD）与 mutation 移除同事务（§4.2/§9.2）
 * - 冲突：本地版本快照 + server_version 覆盖 + 队列清理，同一事务（§6.3）
 * - applyChanges 单事务：全部变更按 sync_seq 顺序落库后才返回（§5.2）
 * - 未知 entity_type 忽略、游标照常前进（§10）
 */
class SqlDelightLocalStore(
    private val db: SyncDatabase,
    private val nowEpochSec: () -> Long = { com.exercitare.shared.currentEpochSec() },
) : LocalStore {

    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true // 本地行/上行 payload 均含默认字段（stem_text=""、kp_ids=[] 等），协议 §4.1 全量字段语义
    }

    private val tables: Map<Pair<String, String>, EntityTable> = buildTables()
    /** scope → (entityType → table)，供 clearScope / getEntity 遍历。 */
    private val tablesByScope: Map<String, Map<String, EntityTable>> =
        tables.entries.groupBy({ it.key.first }, { it.key.second to it.value })
            .mapValues { (_, v) -> v.toMap() }

    init {
        backfillReviewPlanEpochs()
    }

    /**
     * schema v1→v2 升级回填：next_review_at_epoch 默认 0 的存量行从 payload 解析 ISO 回写，
     * 否则升级后存量到期计划在下次 sync 下行/本地评分前不会进入今日队列。
     */
    private fun backfillReviewPlanEpochs() {
        val stale = db.review_dataQueries.reviewPlansWithoutEpoch().executeAsList()
        if (stale.isEmpty()) return
        db.transaction {
            stale.forEach { row ->
                db.review_dataQueries.reviewPlansSetEpoch(nextReviewAtEpochSec(row.payload), row.id)
            }
        }
    }

    // ---------- LocalStore ----------

    override suspend fun getCursor(scope: String): Long =
        db.syncQueries.getCursor(scope).executeAsOneOrNull() ?: 0L

    override suspend fun setCursor(scope: String, cursor: Long) {
        db.syncQueries.upsertCursor(scope, cursor, nowIso())
    }

    override suspend fun pendingMutations(scope: String, limit: Int): List<PendingMutation> =
        db.syncQueries.selectPending(scope, limit.toLong()).executeAsList().map { m ->
            PendingMutation(
                mutationId = m.mutation_id,
                entityType = m.entity_type,
                entityId = m.entity_id,
                op = m.op,
                baseSeq = m.base_seq,
                clientUpdatedAt = m.client_updated_at,
                payload = m.payload?.let { json.parseToJsonElement(it) as JsonObject },
                // mutations.status 只有 PENDING/DEAD；DEAD 不会出现在 selectPending 结果里
                status = if (m.status == "DEAD") LocalSyncStatus.FAILED else LocalSyncStatus.PENDING,
            )
        }

    override suspend fun markSynced(scope: String, mutationId: String, entityId: String, syncSeq: Long) {
        db.transaction {
            val mutation = db.syncQueries.selectMutation(scope, mutationId).executeAsOneOrNull() ?: return@transaction
            db.syncQueries.deleteMutation(mutationId)
            refreshOverlay(scope, mutation.entity_type, mutation.entity_id, syncSeq)
        }
    }

    override suspend fun markFailed(scope: String, mutationId: String, code: String) {
        db.transaction {
            val mutation = db.syncQueries.selectMutation(scope, mutationId).executeAsOneOrNull() ?: return@transaction
            db.syncQueries.markMutationDead(code, mutationId)
            refreshOverlay(scope, mutation.entity_type, mutation.entity_id, mutation.base_seq)
        }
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
        val table = tables[scope to canonicalEntityType(entityType)] ?: return
        db.transaction {
            val local = table.byId(entityId)
            val queue = db.syncQueries.selectEntityMutations(scope, entityTypeAliases(entityType), entityId).executeAsList()
            val adjudicated = queue.firstOrNull { if (mutationId == null) it.status == "PENDING" else it.mutation_id == mutationId }
            val remaining = queue.filter { it.mutation_id != adjudicated?.mutation_id }
            val replace = local == null || syncSeq >= local.syncSeq || local.syncStatus != "SYNCED"
            val displaced = if (remaining.isNotEmpty() || !replace) adjudicated?.payload else local?.payload
            val seq = maxOf(syncSeq, local?.syncSeq ?: 0)
            if (displaced != null) {
                val now = nowEpochSec()
                db.syncQueries.insertSnapshot(
                    scope = scope,
                    entityType = entityType,
                    entityId = entityId,
                    payload = displaced,
                    replacedBySeq = syncSeq,
                    createdAt = UtcTime.formatEpochSec(now),
                    expiresAt = UtcTime.formatEpochSec(now + SNAPSHOT_TTL_SEC),
                )
            }
            adjudicated?.let { db.syncQueries.deleteMutation(it.mutation_id) }
            if (remaining.isNotEmpty()) {
                refreshOverlay(scope, entityType, entityId, seq)
            } else if (replace && serverVersion["deleted_at"] != null && serverVersion["deleted_at"] != JsonNull) {
                table.delete(entityId)
            } else if (replace) {
                table.upsert(entityId, serverVersion.toString(), seq, LocalSyncStatus.SYNCED.name, nowIso())
            }
            db.syncQueries.pruneExpiredSnapshots(nowIso())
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
        val table = tables[scope to canonicalEntityType(entityType)] ?: return
        db.transaction {
            db.syncQueries.selectEntityMutations(scope, entityTypeAliases(entityType), discardedEntityId)
                .executeAsList().forEach { db.syncQueries.deleteMutation(it.mutation_id) }
            table.delete(discardedEntityId)
            val local = table.byId(existingEntityId)
            val queue = db.syncQueries.selectEntityMutations(scope, entityTypeAliases(entityType), existingEntityId).executeAsList()
            val seq = maxOf(syncSeq, local?.syncSeq ?: 0)
            if (queue.isNotEmpty()) {
                refreshOverlay(scope, entityType, existingEntityId, seq)
            } else {
                table.upsert(existingEntityId, serverVersion.toString(), seq, LocalSyncStatus.SYNCED.name, nowIso())
            }
        }
    }

    override suspend fun applyChanges(scope: String, changes: List<PullChange>) {
        val scopeTables = tablesByScope[scope] ?: return
        db.transaction {
            for (c in changes.sortedBy { it.syncSeq }) {
                val table = scopeTables[canonicalEntityType(c.entityType)] ?: continue // §10：未知 entity_type 忽略，游标照常前进
                val local = table.byId(c.entityId)
                val queue = db.syncQueries.selectEntityMutations(scope, entityTypeAliases(c.entityType), c.entityId).executeAsList()
                if (queue.isNotEmpty() || (local != null && local.syncStatus != "SYNCED")) {
                    refreshOverlay(scope, c.entityType, c.entityId, c.syncSeq, preserveStatus = true)
                    continue
                }
                if (local != null && local.syncSeq > c.syncSeq) continue
                when (c.op) {
                    SyncOps.DELETE -> table.delete(c.entityId)
                    else -> table.upsert(
                        c.entityId,
                        (c.payload ?: JsonObject(emptyMap())).toString(),
                        c.syncSeq,
                        LocalSyncStatus.SYNCED.name,
                        c.updatedAt,
                    )
                }
            }
        }
    }

    override suspend fun getEntity(scope: String, entityId: String, entityType: String?): LocalEntity? {
        val scopeTables = tablesByScope[scope] ?: return null
        for ((type, table) in scopeTables) {
            if (entityType != null && canonicalEntityType(entityType) != type) continue
            val row = table.byId(entityId) ?: continue
            return LocalEntity(
                entityType = type,
                entityId = row.id,
                payload = json.parseToJsonElement(row.payload) as JsonObject,
                syncSeq = row.syncSeq,
                status = LocalSyncStatus.valueOf(row.syncStatus),
            )
        }
        return null
    }

    override suspend fun clearScope(scope: String) {
        val scopeTables = tablesByScope[scope] ?: return
        db.transaction {
            scopeTables.values.forEach { it.clear() }
            db.syncQueries.clearScopeMutations(scope)
            db.syncQueries.deleteScopeState(scope)
        }
    }

    override suspend fun rebuildScope(scope: String) {
        db.transaction {
            db.syncQueries.rebuildRemoteScope(scope)
            db.syncQueries.upsertCursor(scope, 0, nowIso())
        }
    }

    private fun refreshOverlay(scope: String, type: String, id: String, syncSeq: Long, preserveStatus: Boolean = false) {
        val table = tables[scope to canonicalEntityType(type)] ?: return
        val local = table.byId(id)
        val seq = maxOf(syncSeq, local?.syncSeq ?: 0)
        db.syncQueries.rebaseEntityMutations(seq, scope, entityTypeAliases(type), id)
        val queue = db.syncQueries.selectEntityMutations(scope, entityTypeAliases(type), id).executeAsList()
        val status = when {
            queue.any { it.status == "PENDING" } -> LocalSyncStatus.PENDING
            queue.isNotEmpty() -> LocalSyncStatus.FAILED
            else -> if (preserveStatus && local != null) LocalSyncStatus.valueOf(local.syncStatus) else LocalSyncStatus.SYNCED
        }
        local?.let { table.upsert(id, it.payload, seq, status.name, nowIso()) }
    }

    // ---------- 本地写入口（测试与后续 Repository 共用；协议 §9.2：本地编辑 → PENDING） ----------

    /** 本地新建/编辑实体：入 mutation 队（PENDING），实体行置 PENDING；op=delete 时删本地行。 */
    fun enqueueLocalChange(scope: String, mutation: PendingMutation) {
        val table = tables[scope to canonicalEntityType(mutation.entityType)]
        db.transaction {
            db.syncQueries.enqueueMutation(
                mutationId = mutation.mutationId,
                scope = scope,
                entityType = mutation.entityType,
                entityId = mutation.entityId,
                op = mutation.op,
                baseSeq = mutation.baseSeq,
                clientUpdatedAt = mutation.clientUpdatedAt,
                payload = if (mutation.op == SyncOps.DELETE) null else mutation.payload?.toString(),
                status = "PENDING",
            )
            if (mutation.op == SyncOps.DELETE) {
                table?.delete(mutation.entityId)
            } else {
                table?.upsert(
                    mutation.entityId,
                    (mutation.payload ?: JsonObject(emptyMap())).toString(),
                    maxOf(mutation.baseSeq, table.byId(mutation.entityId)?.syncSeq ?: 0),
                    LocalSyncStatus.PENDING.name,
                    mutation.clientUpdatedAt,
                )
            }
        }
    }

    /** 冲突快照查询（「历史版本」找回入口，§6.3）。 */
    fun snapshots(scope: String, entityId: String) =
        db.syncQueries.selectSnapshotsForEntity(scope, entityId).executeAsList()

    /** 登出清场：清空全部冲突快照（clearScope 按 §8.3 保留快照，换账号必须全清，防跨号找回）。 */
    fun clearAllSnapshots() {
        db.syncQueries.clearAllSnapshots()
    }

    /** 死信可见性（§9.2）：各 scope 的 DEAD mutation 计数（无死信时为空 map）。 */
    fun deadMutationCounts(): Map<String, Long> =
        db.syncQueries.countDeadMutations().executeAsList().associate { it.scope to it.cnt }

    /** 死信明细（含服务端条目级错误码，旧版本写入的为空串）。 */
    fun deadMutationDetails(): List<DeadMutation> =
        db.syncQueries.selectDeadMutations().executeAsList()
            .map { DeadMutation(it.scope, it.entity_type, it.entity_id, it.op, it.error_code) }

    // ---------- Repository 读路径（直读本地库，离线可用，§9.3；对齐 iOS GRDBLocalStore+Queries.swift） ----------

    /** 全部错题（浏览列表；删除为整行移除的 tombstone，故全表即未删除集）。 */
    fun fetchMistakes(): List<Mistake> =
        db.user_dataQueries.mistakesAll().executeAsList()
            .map { json.decodeFromString<Mistake>(it) }

    /**
     * 今日复习队列（本地生成，算法与服务端一致）：
     * due 过滤与排序下推 SQL（next_review_at_epoch 物化列，epoch 整数比较，
     * 替代 ISO 字符串字典序比较）；mistake 反查按 id 逐条进行
     * （tombstone 已整行移除，查不到即排除），limit 在过滤后截取。
     */
    fun fetchDueReviewItems(nowIso: String, limit: Int = 50): List<TodayItem> {
        val nowSec = UtcTime.parseIsoToEpochSec(nowIso)
        return db.review_dataQueries.reviewPlansDue(nowSec).executeAsList()
            .map { json.decodeFromString<ReviewPlan>(it) }
            .mapNotNull { plan ->
                val mistake = db.user_dataQueries.mistakesById(plan.mistakeId).executeAsOneOrNull()
                    ?: return@mapNotNull null // mistake 已删除（tombstone）
                val decoded = json.decodeFromString<Mistake>(mistake.payload)
                // 归档错题不进入今日队列（计划与历史保留，取消归档后按原 next_review_at 到期）
                if (decoded.isArchived) return@mapNotNull null
                TodayItem(plan = plan, mistake = decoded)
            }
            .take(limit)
    }

    /**
     * 本地复习评分（离线优先，单事务；对齐 iOS recordLocalReview）：
     * 1. ReviewEngine 本地即时计算新状态，回写 review_plans（本地即时反馈；
     *    review_plans 服务端权威，下次 sync 下行以服务端为准，§6.1）
     * 2. review_logs 追加（sync_status=PENDING）
     * 3. mutations 入队（entity_type=review_logs，op=create，append-only 上行 §7），
     *    由 SyncScheduler 30s 防抖触发上行（§9.1），不再直连 POST /review/logs
     *
     * @return ReviewEngine 计算的新状态（UI 即时展示用）
     */
    fun recordLocalReview(planId: String, mistakeId: String, grade: Grade, durationMs: Long = 0): ReviewState {
        val nowSec = nowEpochSec()
        val nowIso = UtcTime.formatEpochSec(nowSec)
        return db.transactionWithResult {
            val row = db.review_dataQueries.reviewPlansById(planId).executeAsOneOrNull()
                ?: throw IllegalStateException("review_plans 不存在: $planId")
            val plan = json.decodeFromString<ReviewPlan>(row.payload)

            val current = ReviewState(
                intervalDays = plan.intervalDays,
                easeFactor = plan.easeFactor,
                reviewCount = plan.reviewCount,
                lapseCount = plan.lapseCount,
                consecutiveRemembered = plan.consecutiveRemembered,
                // 旧服务端 payload 可能缺 mastery：对齐 iOS 兜底 REVIEWING
                mastery = plan.mastery
                    .let { runCatching { Mastery.valueOf(it) }.getOrNull() }
                    ?: Mastery.REVIEWING,
            )
            val next = ReviewEngine.schedule(current, grade)
            val nextAtSec = ReviewEngine.nextReviewAt(next, nowSec)

            // 1. 回写 plan（本地视图；sync_seq/sync_status 保持，等 sync 下行对齐服务端）
            val newPlan = plan.copy(
                nextReviewAt = UtcTime.formatEpochSec(nextAtSec),
                intervalDays = next.intervalDays,
                easeFactor = next.easeFactor,
                reviewCount = next.reviewCount,
                lapseCount = next.lapseCount,
                consecutiveRemembered = next.consecutiveRemembered,
                mastery = next.mastery.name,
            )
            db.review_dataQueries.reviewPlansUpsert(
                id = plan.id,
                payload = json.encodeToString(ReviewPlan.serializer(), newPlan),
                nextReviewAtEpoch = nextAtSec,
                syncSeq = row.sync_seq,
                syncStatus = row.sync_status,
                localUpdatedAt = nowIso,
            )

            // 2+3. review_log 落库（PENDING）+ 上行队列（append-only，§7）
            val log = ReviewLog(
                id = randomUuidV4(),
                planId = planId,
                mistakeId = mistakeId,
                grade = grade.name,
                durationMs = durationMs,
                reviewedAt = nowIso,
            )
            val logJson = json.encodeToString(ReviewLog.serializer(), log)
            db.review_dataQueries.reviewLogsUpsert(
                id = log.id,
                payload = logJson,
                syncSeq = 0,
                syncStatus = LocalSyncStatus.PENDING.name,
                localUpdatedAt = nowIso,
            )
            db.syncQueries.enqueueMutation(
                mutationId = randomUuidV4(),
                scope = SyncScopes.REVIEW_DATA,
                entityType = "review_logs",
                entityId = log.id,
                op = SyncOps.CREATE,
                baseSeq = 0,
                clientUpdatedAt = nowIso,
                payload = logJson,
                status = "PENDING",
            )

            next
        }
    }

    // ---------- catalog 读路径（知识图谱/学科筛选；catalog 仅下行，断网可用，§5.3/§9.3） ----------

    /** 全部学科（树组装与录入/导出的学科筛选共用）。 */
    fun fetchSubjects(): List<Subject> =
        db.catalogQueries.subjectsAll().executeAsList()
            .map { json.decodeFromString(it) }

    /** 全部知识点（树组装在 knowledge/KnowledgeTree.kt 纯函数中，便于单测）。 */
    fun fetchKnowledgePoints(): List<KnowledgePoint> =
        db.catalogQueries.knowledgePointsAll().executeAsList()
            .map { json.decodeFromString(it) }

    /** 全部知识点关联边（前置关系展示用；无数据时返回空表）。 */
    fun fetchKnowledgeEdges(): List<KnowledgeEdge> =
        db.catalogQueries.knowledgeEdgesAll().executeAsList()
            .map { json.decodeFromString(it) }

    /** 全部教材版本（catalog 下行；未同步时为空，设置页回退在线接口）。 */
    fun fetchCurricula(): List<Curriculum> =
        db.catalogQueries.curriculaAll().executeAsList()
            .map { json.decodeFromString(it) }

    /** 全部跨教材知识点映射（对称语义由读取方处理）。 */
    fun fetchKpMappings(): List<KpMapping> =
        db.catalogQueries.kpMappingsAll().executeAsList()
            .map { json.decodeFromString(it) }

    // ---------- 录入链路（拍照/OCR，ARCHITECTURE.md §5） ----------

    /**
     * 拍照或手动录入的本地组合写（content 缺省时沿用拍照图片题干；离线优先，单事务）：
     * 1. mistakes 落库（sync_status=PENDING，ocr_status=NONE——服务端建单后置 RECOGNIZING，
     *    识别完成回写 DONE，均随 sync 下行覆盖，§5.2）
     * 2. mutations 入队（scope=user_data，entity_type=mistake，op=create，payload 全量字段，
     *    协议 §4.1），由 SyncScheduler 30s 防抖触发上行（§9.1）
     *
     * 幂等：同 id 已存在（如重试/重复回调）视为成功，直接返回既有记录，不重复入队。
     *
     * @return 本地新建的错题（UI 即时展示用）
     */
    fun createLocalMistake(
        subjectId: Int,
        difficulty: Int,
        objectKey: String,
        id: String = randomUuidV4(),
        content: MistakeContent? = null,
        source: String = "capture",
        kpIds: List<Long> = emptyList(),
        tagIds: List<String> = emptyList(),
    ): Mistake {
        val nowIso = nowIso()
        return db.transactionWithResult {
            db.user_dataQueries.mistakesById(id).executeAsOneOrNull()?.let {
                return@transactionWithResult json.decodeFromString<Mistake>(it.payload) // 幂等命中
            }
            val mistake = Mistake(
                id = id,
                subjectId = subjectId,
                content = content ?: MistakeContent(images = listOf(objectKey)),
                source = source,
                difficulty = difficulty,
                kpIds = kpIds,
                tagIds = tagIds,
                createdAt = nowIso,
                updatedAt = nowIso,
            )
            val payload = json.encodeToString(Mistake.serializer(), mistake)
            db.user_dataQueries.mistakesUpsert(
                id = id,
                payload = payload,
                syncSeq = 0,
                syncStatus = LocalSyncStatus.PENDING.name,
                localUpdatedAt = nowIso,
            )
            db.syncQueries.enqueueMutation(
                mutationId = randomUuidV4(),
                scope = SyncScopes.USER_DATA,
                entityType = "mistake",
                entityId = id,
                op = SyncOps.CREATE,
                baseSeq = 0,
                clientUpdatedAt = nowIso,
                payload = uploadMistakePayload(payload, null),
                status = "PENDING",
            )
            mistake
        }
    }

    // ---------- 错题本地编辑（离线优先，§4.1 全量 payload；对齐 iOS updateLocalMistake） ----------

    /**
     * 错题编辑（打标/字段修改）的单事务落库：
     * 1. mistakes payload 全量回写 + sync_status=PENDING + local_updated_at（本地库 SSOT，
     *    保存后列表即时反映，§9.2）
     * 2. mutations 入队（scope=user_data，entity_type=mistake，op=update，payload 全量字段
     *    含 tag_ids 全量替换语义，§4.1），base_seq 取本地已知的该实体最大 sync_seq；
     *    由 SyncScheduler 30s 防抖触发上行（§9.1），冲突按 §6.3 快照 + 服务端覆盖收敛
     *
     * @return 回写后的错题（UI 即时展示用）
     */
    fun updateLocalMistake(mistake: Mistake): Mistake {
        val nowIso = nowIso()
        return db.transactionWithResult {
            val row = db.user_dataQueries.mistakesById(mistake.id).executeAsOneOrNull()
                ?: throw IllegalStateException("mistakes 不存在: ${mistake.id}")
            val updated = mistake.copy(updatedAt = nowIso)
            val payload = json.encodeToString(Mistake.serializer(), updated)
            val previous = runCatching { json.decodeFromString<Mistake>(row.payload) }.getOrNull()
            val archivedChange = previous?.let { it.isArchived != updated.isArchived }
                ?.takeIf { it }?.let { updated.isArchived }
            db.user_dataQueries.mistakesUpsert(
                id = updated.id,
                payload = payload,
                syncSeq = row.sync_seq,
                syncStatus = LocalSyncStatus.PENDING.name,
                localUpdatedAt = nowIso,
            )
            db.syncQueries.enqueueMutation(
                mutationId = randomUuidV4(),
                scope = SyncScopes.USER_DATA,
                entityType = "mistake",
                entityId = updated.id,
                op = SyncOps.UPDATE,
                baseSeq = row.sync_seq,
                clientUpdatedAt = nowIso,
                payload = uploadMistakePayload(payload, archivedChange),
                status = "PENDING",
            )
            updated
        }
    }

    /** 上行 payload：去掉下行专用的 archived_at；仅归档状态变化时带 archived（缺省 = 不改，§7.1）。 */
    private fun uploadMistakePayload(payload: String, archived: Boolean?): String {
        val obj = json.parseToJsonElement(payload) as JsonObject
        val out = obj.toMutableMap().apply {
            remove("archived_at")
            if (archived != null) put("archived", JsonPrimitive(archived))
        }
        return json.encodeToString(JsonObject.serializer(), JsonObject(out))
    }

    fun deleteLocalMistake(id: String) {
        val nowIso = nowIso()
        db.transaction {
            val row = db.user_dataQueries.mistakesById(id).executeAsOneOrNull()
                ?: throw IllegalStateException("mistakes 不存在: $id")
            db.user_dataQueries.mistakesDelete(id)
            db.syncQueries.enqueueMutation(
                mutationId = randomUuidV4(),
                scope = SyncScopes.USER_DATA,
                entityType = "mistake",
                entityId = id,
                op = SyncOps.DELETE,
                baseSeq = row.sync_seq,
                clientUpdatedAt = nowIso,
                payload = null,
                status = "PENDING",
            )
        }
    }

    /** OCR 命中既有错题：删除本次候选及其创建队列，保留服务端返回的既有记录。 */
    fun applyDuplicateOcrConfirmation(candidateId: String, mistake: Mistake) {
        db.transaction {
            db.syncQueries.selectEntityMutations(
                SyncScopes.USER_DATA, listOf("mistake", "mistakes"), candidateId,
            ).executeAsList().forEach { db.syncQueries.deleteMutation(it.mutation_id) }
            db.user_dataQueries.mistakesDelete(candidateId)
            val syncSeq = db.user_dataQueries.mistakesById(mistake.id).executeAsOneOrNull()?.sync_seq ?: 0
            db.user_dataQueries.mistakesUpsert(
                id = mistake.id,
                payload = json.encodeToString(Mistake.serializer(), mistake),
                syncSeq = syncSeq,
                syncStatus = LocalSyncStatus.SYNCED.name,
                localUpdatedAt = nowIso(),
            )
        }
    }

    // ---------- 标签（user_data 域一等实体；离线优先：本地落库 PENDING + mutation 入队，§4.1/§9.2） ----------

    /** 全部标签（含系统预置：payload user_id 为 null），按 sort_order + name 排序。 */
    fun fetchTags(): List<Tag> =
        db.user_dataQueries.tagsAll().executeAsList()
            .map { json.decodeFromString<Tag>(it) }
            .sortedWith(compareBy({ it.sortOrder }, { it.name }))

    /**
     * 本地新建标签（单事务，对齐 createLocalMistake 模式）：tags 落库 PENDING +
     * mutations 入队（entity_type=tag，op=create，payload 全量字段，服务端只读
     * name/type/sort_order，其余字段忽略）。
     * 本地行 user_id 置 ""（非 null），避免未下行前被误判为系统预置；服务端下行后覆盖为真实归属。
     * 幂等：同 id 已存在（重试/重复回调）直接返回既有记录，不重复入队。
     */
    fun createLocalTag(name: String, id: String = randomUuidV4()): Tag {
        val nowIso = nowIso()
        return db.transactionWithResult {
            db.user_dataQueries.tagsById(id).executeAsOneOrNull()?.let {
                return@transactionWithResult json.decodeFromString<Tag>(it.payload) // 幂等命中
            }
            val tag = Tag(
                id = id,
                userId = "",
                name = name,
                sortOrder = (fetchTags().maxOfOrNull { it.sortOrder } ?: -1) + 1, // 新建排末尾
                createdAt = nowIso,
                updatedAt = nowIso,
            )
            val payload = json.encodeToString(Tag.serializer(), tag)
            db.user_dataQueries.tagsUpsert(
                id = id,
                payload = payload,
                syncSeq = 0,
                syncStatus = LocalSyncStatus.PENDING.name,
                localUpdatedAt = nowIso,
            )
            db.syncQueries.enqueueMutation(
                mutationId = randomUuidV4(),
                scope = SyncScopes.USER_DATA,
                entityType = "tag",
                entityId = id,
                op = SyncOps.CREATE,
                baseSeq = 0,
                clientUpdatedAt = nowIso,
                payload = payload,
                status = "PENDING",
            )
            tag
        }
    }

    /** 本地重命名标签（单事务）：payload 回写 PENDING + op=update mutation 入队（base_seq 取已知 sync_seq）。 */
    fun renameLocalTag(tagId: String, newName: String): Tag {
        val nowIso = nowIso()
        return db.transactionWithResult {
            val row = db.user_dataQueries.tagsById(tagId).executeAsOneOrNull()
                ?: throw IllegalStateException("tags 不存在: $tagId")
            val updated = json.decodeFromString<Tag>(row.payload).copy(name = newName, updatedAt = nowIso)
            val payload = json.encodeToString(Tag.serializer(), updated)
            db.user_dataQueries.tagsUpsert(
                id = tagId,
                payload = payload,
                syncSeq = row.sync_seq,
                syncStatus = LocalSyncStatus.PENDING.name,
                localUpdatedAt = nowIso,
            )
            db.syncQueries.enqueueMutation(
                mutationId = randomUuidV4(),
                scope = SyncScopes.USER_DATA,
                entityType = "tag",
                entityId = tagId,
                op = SyncOps.UPDATE,
                baseSeq = row.sync_seq,
                clientUpdatedAt = nowIso,
                payload = payload,
                status = "PENDING",
            )
            updated
        }
    }

    /** 本地删除标签（单事务）：op=delete mutation 入队（payload 空）+ 整行移除（tags 硬删，无 tombstone）。 */
    fun deleteLocalTag(tagId: String) {
        val nowIso = nowIso()
        db.transaction {
            val row = db.user_dataQueries.tagsById(tagId).executeAsOneOrNull()
                ?: throw IllegalStateException("tags 不存在: $tagId")
            db.syncQueries.enqueueMutation(
                mutationId = randomUuidV4(),
                scope = SyncScopes.USER_DATA,
                entityType = "tag",
                entityId = tagId,
                op = SyncOps.DELETE,
                baseSeq = row.sync_seq,
                clientUpdatedAt = nowIso,
                payload = null,
                status = "PENDING",
            )
            db.user_dataQueries.tagsDelete(tagId)
            // 乐观摘除本地错题对该标签的引用（服务端级联后随下行收敛，LWW 下结果一致，§7.1）
            for (m in db.user_dataQueries.mistakesRowsAll().executeAsList()) {
                val mistake = runCatching { json.decodeFromString<Mistake>(m.payload) }.getOrNull() ?: continue
                if (tagId !in mistake.tagIds) continue
                db.user_dataQueries.mistakesUpsert(
                    id = m.id,
                    payload = json.encodeToString(Mistake.serializer(), mistake.copy(tagIds = mistake.tagIds - tagId)),
                    syncSeq = m.sync_seq,
                    syncStatus = m.sync_status,
                    localUpdatedAt = m.local_updated_at,
                )
            }
        }
    }

    // ---------- 内部 ----------

    private fun nowIso(): String = UtcTime.formatEpochSec(nowEpochSec())

    /** 从 review_plans 全量 JSON payload 提取 next_review_at 的 epoch 秒；缺失/空/非法为 0（不参与到期）。 */
    private fun nextReviewAtEpochSec(payload: String): Long {
        val iso = runCatching {
            (json.parseToJsonElement(payload) as? JsonObject)
                ?.get("next_review_at")?.jsonPrimitive?.contentOrNull
        }.getOrNull()
        if (iso.isNullOrBlank()) return 0L
        return runCatching { UtcTime.parseIsoToEpochSec(iso) }.getOrDefault(0L)
    }

    /** UUID v4（协议 §3.1：客户端可创建实体由客户端生成；kotlin.random 即可，非安全敏感场景）。 */
    private fun randomUuidV4(): String {
        val bytes = Random.nextBytes(16)
        bytes[6] = (bytes[6].toInt() and 0x0F or 0x40).toByte() // version 4
        bytes[8] = (bytes[8].toInt() and 0x3F or 0x80).toByte() // variant 10
        val hex = bytes.joinToString("") { (it.toInt() and 0xFF).toString(16).padStart(2, '0') }
        return "${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-" +
            "${hex.substring(16, 20)}-${hex.substring(20)}"
    }

    private fun buildTables(): Map<Pair<String, String>, EntityTable> {
        val u = db.user_dataQueries
        val r = db.review_dataQueries
        val p = db.practice_dataQueries
        val c = db.catalogQueries
        return mapOf(
            (SyncScopes.USER_DATA to "mistake") to entityTable(
                u::mistakesUpsert, u::mistakesById, u::mistakesDelete, u::mistakesMarkSynced, u::mistakesMarkFailed, u::mistakesClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.USER_DATA to "tag") to entityTable(
                u::tagsUpsert, u::tagsById, u::tagsDelete, u::tagsMarkSynced, u::tagsMarkFailed, u::tagsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.USER_DATA to "mistake_kps") to entityTable(
                u::mistakeKpsUpsert, u::mistakeKpsById, u::mistakeKpsDelete, u::mistakeKpsMarkSynced, u::mistakeKpsMarkFailed, u::mistakeKpsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.USER_DATA to "mistake_tags") to entityTable(
                u::mistakeTagsUpsert, u::mistakeTagsById, u::mistakeTagsDelete, u::mistakeTagsMarkSynced, u::mistakeTagsMarkFailed, u::mistakeTagsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.REVIEW_DATA to "review_plan") to entityTable(
                // review_plans 带 next_review_at_epoch 物化列：upsert 时从 payload 解析写入（due 过滤下推 SQL）
                { id, payload, syncSeq, syncStatus, localUpdatedAt ->
                    r.reviewPlansUpsert(id, payload, nextReviewAtEpochSec(payload), syncSeq, syncStatus, localUpdatedAt)
                },
                r::reviewPlansById, r::reviewPlansDelete, r::reviewPlansMarkSynced, r::reviewPlansMarkFailed, r::reviewPlansClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.REVIEW_DATA to "review_log") to entityTable(
                r::reviewLogsUpsert, r::reviewLogsById, r::reviewLogsDelete, r::reviewLogsMarkSynced, r::reviewLogsMarkFailed, r::reviewLogsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.PRACTICE_DATA to "generated_problem") to entityTable(
                p::generatedProblemsUpsert, p::generatedProblemsById, p::generatedProblemsDelete, p::generatedProblemsMarkSynced, p::generatedProblemsMarkFailed, p::generatedProblemsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.PRACTICE_DATA to "practice_set") to entityTable(
                p::practiceSetsUpsert, p::practiceSetsById, p::practiceSetsDelete, p::practiceSetsMarkSynced, p::practiceSetsMarkFailed, p::practiceSetsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.PRACTICE_DATA to "practice_item") to entityTable(
                p::practiceItemsUpsert, p::practiceItemsById, p::practiceItemsDelete, p::practiceItemsMarkSynced, p::practiceItemsMarkFailed, p::practiceItemsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.PRACTICE_DATA to "practice_attempt") to entityTable(
                p::practiceAttemptsUpsert, p::practiceAttemptsById, p::practiceAttemptsDelete, p::practiceAttemptsMarkSynced, p::practiceAttemptsMarkFailed, p::practiceAttemptsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.CATALOG to "subject") to entityTable(
                c::subjectsUpsert, c::subjectsById, c::subjectsDelete, c::subjectsMarkSynced, c::subjectsMarkFailed, c::subjectsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.CATALOG to "knowledge_point") to entityTable(
                c::knowledgePointsUpsert, c::knowledgePointsById, c::knowledgePointsDelete, c::knowledgePointsMarkSynced, c::knowledgePointsMarkFailed, c::knowledgePointsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.CATALOG to "knowledge_edge") to entityTable(
                c::knowledgeEdgesUpsert, c::knowledgeEdgesById, c::knowledgeEdgesDelete, c::knowledgeEdgesMarkSynced, c::knowledgeEdgesMarkFailed, c::knowledgeEdgesClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.CATALOG to "curriculum") to entityTable(
                c::curriculaUpsert, c::curriculaById, c::curriculaDelete, c::curriculaMarkSynced, c::curriculaMarkFailed, c::curriculaClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.CATALOG to "kp_mapping") to entityTable(
                c::kpMappingsUpsert, c::kpMappingsById, c::kpMappingsDelete, c::kpMappingsMarkSynced, c::kpMappingsMarkFailed, c::kpMappingsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.CATALOG to "competition_track") to entityTable(
                c::competitionTracksUpsert, c::competitionTracksById, c::competitionTracksDelete, c::competitionTracksMarkSynced, c::competitionTracksMarkFailed, c::competitionTracksClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.CATALOG to "competition_node") to entityTable(
                c::competitionNodesUpsert, c::competitionNodesById, c::competitionNodesDelete, c::competitionNodesMarkSynced, c::competitionNodesMarkFailed, c::competitionNodesClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.CATALOG to "competition_edge") to entityTable(
                c::competitionEdgesUpsert, c::competitionEdgesById, c::competitionEdgesDelete, c::competitionEdgesMarkSynced, c::competitionEdgesMarkFailed, c::competitionEdgesClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.PRACTICE_DATA to "bank_problem") to entityTable(
                p::generatedProblemsUpsert, p::generatedProblemsById, p::generatedProblemsDelete, p::generatedProblemsMarkSynced, p::generatedProblemsMarkFailed, p::generatedProblemsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.PRACTICE_DATA to "bank_practice_set") to entityTable(
                p::practiceSetsUpsert, p::practiceSetsById, p::practiceSetsDelete, p::practiceSetsMarkSynced, p::practiceSetsMarkFailed, p::practiceSetsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.PRACTICE_DATA to "bank_practice_item") to entityTable(
                p::practiceItemsUpsert, p::practiceItemsById, p::practiceItemsDelete, p::practiceItemsMarkSynced, p::practiceItemsMarkFailed, p::practiceItemsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
            (SyncScopes.PRACTICE_DATA to "bank_practice_attempt") to entityTable(
                p::practiceAttemptsUpsert, p::practiceAttemptsById, p::practiceAttemptsDelete, p::practiceAttemptsMarkSynced, p::practiceAttemptsMarkFailed, p::practiceAttemptsClear,
            ) { EntityRow(it.id, it.payload, it.sync_seq, it.sync_status) },
        )
    }

    private fun <T : Any> entityTable(
        upsert: (String, String, Long, String, String) -> QueryResult<Long>,
        byId: (String) -> app.cash.sqldelight.Query<T>,
        delete: (String) -> QueryResult<Long>,
        markSynced: (Long?, String) -> QueryResult<Long>,
        markFailed: (String) -> QueryResult<Long>,
        clear: () -> QueryResult<Long>,
        row: (T) -> EntityRow,
    ) = EntityTable(
        upsert = { id, payload, syncSeq, syncStatus, localUpdatedAt ->
            upsert(id, payload, syncSeq, syncStatus, localUpdatedAt)
        },
        byId = { id -> byId(id).executeAsOneOrNull()?.let(row) },
        delete = { id -> delete(id) },
        markSynced = { id, syncSeq -> markSynced(syncSeq, id) },
        markFailed = { id -> markFailed(id) },
        clear = { clear() },
    )
}
