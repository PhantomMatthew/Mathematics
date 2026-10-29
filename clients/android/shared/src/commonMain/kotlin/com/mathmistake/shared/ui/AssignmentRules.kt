package com.mathmistake.shared.ui

import com.mathmistake.shared.model.NotificationPreferencesRequest
import com.mathmistake.shared.model.QuietHours

/** 纯校验结果：error 非空即失败。 */
data class Parsed<T>(val value: T? = null, val error: String? = null) {
    val ok: Boolean get() = error == null
}

const val REMINDER_OFFSET_MAX_HOURS = 168
const val REMINDER_OFFSET_MAX_COUNT = 3
const val DEFAULT_REMINDER_OFFSET_HOURS = 24
const val DUE_HOURS_MAX = 24 * 365

/** 提醒偏移输入（逗号/空格分隔小时数）：每项 1..168、最多 3 个、去重升序；空白 = 不提醒。 */
fun parseReminderOffsets(text: String): Parsed<List<Int>> {
    val parts = text.split(',', '，', ' ', '、', '\n').map { it.trim() }.filter { it.isNotEmpty() }
    val nums = parts.map { it.toIntOrNull() ?: return Parsed(error = "提醒偏移需为整数小时：$it") }
    if (nums.any { it !in 1..REMINDER_OFFSET_MAX_HOURS }) {
        return Parsed(error = "每项提醒偏移需在 1-$REMINDER_OFFSET_MAX_HOURS 小时之间")
    }
    val distinct = nums.distinct().sorted()
    if (distinct.size > REMINDER_OFFSET_MAX_COUNT) return Parsed(error = "最多设置 $REMINDER_OFFSET_MAX_COUNT 个提醒")
    return Parsed(distinct)
}

/** 截止输入为“从现在起 N 小时后”；空白 = 未设置（value=null 且 ok）。 */
fun parseDueHours(text: String): Parsed<Int?> {
    val t = text.trim()
    if (t.isEmpty()) return Parsed(null)
    val n = t.toIntOrNull()
    if (n == null || n !in 1..DUE_HOURS_MAX) return Parsed(error = "截止需为未来 1-$DUE_HOURS_MAX 小时内的整数")
    return Parsed(n)
}

/** 提醒偏移必须晚于/不超过截止前的合理范围；无截止却带偏移会被服务端 400，故联动校验。 */
fun validateOffsetsWithDue(hasDue: Boolean, offsets: List<Int>): String? =
    if (!hasDue && offsets.isNotEmpty()) "未设置截止时间时不能设置提醒" else null

private val HHMM = Regex("^([01]\\d|2[0-3]):[0-5]\\d$")

fun isValidHHMM(s: String): Boolean = HHMM.matches(s)

/** 免打扰校验：起止 HH:MM、start≠end、时区非空；关闭时返回 quiet_hours=null 的请求。 */
fun buildQuietHoursRequest(
    review: Boolean,
    assignment: Boolean,
    system: Boolean,
    quietEnabled: Boolean,
    start: String,
    end: String,
    timezone: String,
): Parsed<NotificationPreferencesRequest> {
    val cats = com.mathmistake.shared.model.NotificationCategories(review, assignment, system)
    if (!quietEnabled) return Parsed(NotificationPreferencesRequest(cats, null))
    if (!isValidHHMM(start) || !isValidHHMM(end)) return Parsed(error = "时间格式应为 HH:MM（如 22:00）")
    if (start == end) return Parsed(error = "开始与结束时间不能相同")
    if (timezone.isBlank()) return Parsed(error = "请填写时区（如 Asia/Shanghai）")
    return Parsed(NotificationPreferencesRequest(cats, QuietHours(start, end, timezone.trim())))
}

/** 免打扰区间是否跨午夜（结束 ≤ 开始，按字典序即可比较 HH:MM）。 */
fun isOvernight(start: String, end: String): Boolean = isValidHHMM(start) && isValidHHMM(end) && end < start

/** 已撤回作业不可编辑/催交；过期超 7 天由服务端 409 ASSIGNMENT_EXPIRED 兜底。 */
fun canManageAssignmentReminders(withdrawn: Boolean): Boolean = !withdrawn
