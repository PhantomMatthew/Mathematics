package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.time.UtcTime

private const val DAY_SEC = 86_400L

/**
 * 日期选择器返回的是“所选日期的 UTC 零点毫秒”；与本地时分、设备 UTC 偏移合成绝对时刻（epoch 秒）。
 * offsetSec 由调用方按设备时区传入，便于单测。
 */
fun localDateTimeToEpochSec(dateUtcMillis: Long, hour: Int, minute: Int, offsetSec: Int): Long =
    dateUtcMillis.floorDiv(1000L) + hour * 3600L + minute * 60L - offsetSec

/** 截止必须晚于当前；null = 通过。 */
fun validateDueEpoch(dueEpochSec: Long, nowEpochSec: Long): String? =
    if (dueEpochSec <= nowEpochSec) "截止时间必须晚于当前时间" else null

/** 展示用：本地 yyyy-MM-dd HH:mm。 */
fun formatLocalDateTime(epochSec: Long, offsetSec: Int): String =
    UtcTime.formatEpochSec(epochSec + offsetSec).substring(0, 16).replace('T', ' ')

/** 日期范围（含首尾日）→ [from, to) 的 RFC3339 UTC：from=起始日本地零点，to=结束日次日本地零点。 */
fun createdRangeBounds(startUtcMillis: Long?, endUtcMillis: Long?, offsetSec: Int): Pair<String?, String?> {
    val from = startUtcMillis?.let { UtcTime.formatEpochSec(it.floorDiv(1000L) - offsetSec) }
    val to = endUtcMillis?.let { UtcTime.formatEpochSec(it.floorDiv(1000L) + DAY_SEC - offsetSec) }
    return from to to
}

fun manualPickCandidates(mistakes: List<Mistake>, showArchived: Boolean, selected: Set<String>): List<Mistake> =
    if (showArchived) mistakes else mistakes.filter { !it.isArchived || it.id in selected }

fun createdRangeLabel(from: String?, to: String?): String =
    if (from == null && to == null) "创建时间" else "创建 ${from?.take(10) ?: "…"} ~ ${to?.take(10) ?: "…"}"
