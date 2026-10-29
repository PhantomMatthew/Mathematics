package com.mathmistake.shared.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/**
 * 同步协议模型（SYNC_PROTOCOL.md v1.0）。
 * 四个 scope 独立游标、独立 push/pull；游标语义：cursor = 已成功应用的最大 sync_seq。
 */

/** 同步域（协议 §2）。catalog 仅下行，其余双向。 */
object SyncScopes {
    const val USER_DATA = "user_data"
    const val REVIEW_DATA = "review_data"
    const val PRACTICE_DATA = "practice_data"
    const val CATALOG = "catalog"

    /** catalog 先行（知识体系是展示前提），其余可并行（协议 §8.1） */
    val ALL = listOf(CATALOG, USER_DATA, REVIEW_DATA, PRACTICE_DATA)
}

object SyncOps {
    const val CREATE = "create"
    const val UPDATE = "update"
    const val DELETE = "delete"
    const val UPSERT = "upsert"
}

// ========== 上行：Push（协议 §4）==========

@Serializable
data class Mutation(
    @SerialName("mutation_id") val mutationId: String, // 客户端生成，幂等键
    @SerialName("entity_type") val entityType: String,
    @SerialName("entity_id") val entityId: String,
    val op: String, // create | update | delete
    @SerialName("base_seq") val baseSeq: Long, // 客户端已知的该实体最大 sync_seq；新实体为 0
    @SerialName("client_updated_at") val clientUpdatedAt: String,
    /** 全量实体字段（非字段级 diff，协议 §4.1）；delete 可为空 */
    val payload: JsonObject? = null,
)

@Serializable
data class PushRequest(
    val scope: String,
    val mutations: List<Mutation>,
)

object MutationStatus {
    const val APPLIED = "applied"
    const val DUPLICATE = "duplicate" // 幂等命中，同 applied
    const val CONFLICT = "conflict"
    const val ERROR = "error"
}

/** push 逐条裁决结果（协议 §4.2）。 */
@Serializable
data class MutationResult(
    @SerialName("mutation_id") val mutationId: String,
    val status: String,
    @SerialName("entity_id") val entityId: String = "",
    @SerialName("entity_type") val entityType: String = "",
    @SerialName("sync_seq") val syncSeq: Long = 0,
    /** status=conflict 时服务端当前完整实体，客户端用它覆盖本地（协议 §6.3） */
    @SerialName("server_version") val serverVersion: JsonObject? = null,
    val code: String = "",
    val message: String = "",
)

@Serializable
data class PushResponse(
    val scope: String,
    val results: List<MutationResult> = emptyList(),
    @SerialName("server_time") val serverTime: String = "",
)

// ========== 下行：Pull（协议 §5）==========

@Serializable
data class PullChange(
    @SerialName("sync_seq") val syncSeq: Long,
    @SerialName("entity_type") val entityType: String,
    @SerialName("entity_id") val entityId: String,
    val op: String, // upsert | delete（tombstone 已合入同一序列，协议 §5.2）
    @SerialName("updated_at") val updatedAt: String = "",
    val payload: JsonObject? = null,
)

@Serializable
data class PullResponse(
    val scope: String,
    val changes: List<PullChange> = emptyList(),
    @SerialName("next_cursor") val nextCursor: Long,
    @SerialName("has_more") val hasMore: Boolean = false,
    @SerialName("server_time") val serverTime: String = "",
)
