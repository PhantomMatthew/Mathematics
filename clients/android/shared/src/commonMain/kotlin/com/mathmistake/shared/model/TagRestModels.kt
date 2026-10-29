package com.mathmistake.shared.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** GET /tags 响应（含系统预置标签与 mistake_count）。 */
@Serializable
data class TagList(val items: List<Tag> = emptyList())

@Serializable
data class CreateTagRequest(
    val id: String? = null,
    val name: String,
    @SerialName("sort_order") val sortOrder: Int? = null,
)

@Serializable
data class UpdateTagRequest(
    val name: String? = null,
    @SerialName("sort_order") val sortOrder: Int? = null,
)

/** DELETE /tags/{id} 响应。 */
@Serializable
data class DeleteTagResponse(@SerialName("detached_mistakes") val detachedMistakes: Int = 0)

/** GET /mistakes 分页包络。 */
@Serializable
data class MistakePage(
    val items: List<Mistake> = emptyList(),
    @SerialName("next_cursor") val nextCursor: String? = null,
    @SerialName("has_more") val hasMore: Boolean = false,
)

/** GET /mistakes 的 archived 参数。 */
enum class ArchivedParam(val wire: String) { EXCLUDE("exclude"), ONLY("only"), INCLUDE("include") }

/** POST /mistakes/batch 请求。 */
@Serializable
data class MistakeBatchRequest(
    val ids: List<String>,
    val action: String,
    @SerialName("tag_id") val tagId: String? = null,
)

@Serializable
data class MistakeBatchItem(
    val id: String,
    val status: String = BatchItemStatus.OK,
    val changed: Boolean = false,
    val code: String = "",
    val message: String = "",
    @SerialName("sync_seq") val syncSeq: Long? = null,
)

/** POST /mistakes/batch 响应：部分成功亦为 200，以逐项 status 判断。 */
@Serializable
data class MistakeBatchResponse(
    val results: List<MistakeBatchItem> = emptyList(),
    val succeeded: Int = 0,
    val failed: Int = 0,
)

fun BatchAction.wire(): String = name.lowercase()
