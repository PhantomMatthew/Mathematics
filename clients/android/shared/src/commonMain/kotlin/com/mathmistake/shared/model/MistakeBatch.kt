package com.mathmistake.shared.model

/** 批量操作类型（对齐 POST /mistakes/batch 的 action；客户端离线时走本地 + sync 实现）。 */
enum class BatchAction { ADD_TAG, REMOVE_TAG, ARCHIVE, UNARCHIVE, DELETE }

object BatchItemStatus {
    const val OK = "ok"
    const val NOT_FOUND = "not_found"
    const val ERROR = "error"
}

data class BatchItemResult(
    val id: String,
    val status: String,
    /** false = 幂等空操作。 */
    val changed: Boolean = false,
    val code: String = "",
)

data class BatchResult(val results: List<BatchItemResult>) {
    val succeeded: Int get() = results.count { it.status == BatchItemStatus.OK }
    val failed: Int get() = results.size - succeeded
}

const val BATCH_MAX_IDS = 100
