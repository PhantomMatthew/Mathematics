package com.mathmistake.shared.ui

import com.mathmistake.shared.model.PracticeAnswer
import com.mathmistake.shared.model.PracticeItemView
import kotlin.random.Random
import kotlin.time.TimeSource

/**
 * 作答草稿（纯 Kotlin，无 Compose 依赖，便于单测）：
 * 一题一页的答题 UI 每切到一题调用 focus()，记录答案调用 answer()，
 * 交卷时 export() 导出 POST /practice/sets/{id}/answers 的 answers 列表。
 *
 * 时长口径：focus() 进入某题开始计时，切走/交卷时结算累加（回看同一题累加多段）。
 *
 * 幂等口径：每题首次产生非空答案或首次交卷时生成一个 attemptId（UUID v4），草稿存续期间
 * 稳定不变，提交重试/双击复用同一 id，服务端按 attempt_id 去重。
 */
class PracticeDraft(
    nowMs: () -> Long = defaultNowMs(),
    newAttemptId: () -> String = ::randomUuidV4,
) {
    private val nowMs: () -> Long = nowMs
    private val newAttemptId: () -> String = newAttemptId
    private val answers = LinkedHashMap<String, String>()
    private val attemptIds = LinkedHashMap<String, String>()
    private val durationsMs = LinkedHashMap<String, Long>()
    private var focusedItemId: String? = null
    private var focusedAtMs: Long = 0

    /** 切到某题展示：结算上一题时长，开始本题计时。 */
    fun focus(itemId: String) {
        settleFocused()
        focusedItemId = itemId
        focusedAtMs = nowMs()
    }

    /** 记录/覆盖某题答案（选项 key 或主观题文本）；首次非空作答生成幂等 attemptId。 */
    fun answer(itemId: String, value: String) {
        if (value.isNotBlank() && itemId !in attemptIds) {
            attemptIds[itemId] = newAttemptId()
        }
        answers[itemId] = value
    }

    fun answerOf(itemId: String): String = answers[itemId].orEmpty()

    /** 已作答题数（非空答案）。 */
    val answeredCount: Int get() = answers.values.count { it.isNotBlank() }

    /**
     * 导出交卷列表（顺序按 items 的 seq，由调用方传入排序后的题目）；
     * 未作答的题 user_answer 为空串，duration_ms 为累计停留时长；attempt_id 在此补生成并保持稳定，
     * 重试交卷不会为留空的题产生第二条作答。
     */
    fun export(items: List<PracticeItemView>): List<PracticeAnswer> {
        settleFocused()
        focusedItemId = null
        return items.map { item ->
            PracticeAnswer(
                itemId = item.itemId,
                userAnswer = answers[item.itemId].orEmpty(),
                durationMs = durationsMs[item.itemId] ?: 0,
                attemptId = attemptIds.getOrPut(item.itemId, newAttemptId),
            )
        }
    }

    private fun settleFocused() {
        val id = focusedItemId ?: return
        val elapsed = (nowMs() - focusedAtMs).coerceAtLeast(0)
        durationsMs[id] = (durationsMs[id] ?: 0) + elapsed
    }

    companion object {
        /** 单调时钟（common 标准库 TimeSource），只用于时长差值。 */
        fun defaultNowMs(): () -> Long {
            val origin = TimeSource.Monotonic.markNow()
            return { origin.elapsedNow().inWholeMilliseconds }
        }
    }
}

/** UUID v4（kotlin.random 即可，幂等锚点非安全敏感场景；与 SqlDelightLocalStore 同款实现）。 */
internal fun randomUuidV4(): String {
    val bytes = Random.nextBytes(16)
    bytes[6] = (bytes[6].toInt() and 0x0F or 0x40).toByte() // version 4
    bytes[8] = (bytes[8].toInt() and 0x3F or 0x80).toByte() // variant 10
    val hex = bytes.joinToString("") { (it.toInt() and 0xFF).toString(16).padStart(2, '0') }
    return "${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-" +
        "${hex.substring(16, 20)}-${hex.substring(20)}"
}
