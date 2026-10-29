package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.model.Tag

/** 标签规则（与服务端 REST/sync 同一套，SYNC_PROTOCOL §7.1）；本地先校验以避免死信。 */
object TagLimits {
    const val NAME_MAX = 20
    const val PER_USER = 50
    const val PER_MISTAKE = 10
}

class TagRuleException(val code: String, message: String) : IllegalArgumentException(message)

private fun isForbiddenChar(c: Char): Boolean = when (c.category) {
    CharCategory.CONTROL, CharCategory.FORMAT, CharCategory.LINE_SEPARATOR, CharCategory.PARAGRAPH_SEPARATOR -> true
    else -> false
}

/** 按 code point 计数（代理对算 1 个字符）。 */
private fun codePointLength(s: String): Int = s.count { !it.isLowSurrogate() }

/**
 * 校验并规范化标签名：trim 后 1..20 字符、无控制/零宽/双向控制字符，
 * 与其它自有标签大小写不敏感不重名（selfId = 重命名自身，不与自己比较）。
 * 违反抛 TagRuleException（code 对齐服务端 TAG_NAME_INVALID / TAG_NAME_DUPLICATE）。
 */
fun normalizeTagName(raw: String, existing: List<Tag>, selfId: String? = null): String {
    val name = raw.trim()
    if (name.isEmpty()) throw TagRuleException("TAG_NAME_INVALID", "标签名不能为空")
    if (codePointLength(name) > TagLimits.NAME_MAX) {
        throw TagRuleException("TAG_NAME_INVALID", "标签名不能超过 ${TagLimits.NAME_MAX} 个字符")
    }
    if (name.any(::isForbiddenChar)) throw TagRuleException("TAG_NAME_INVALID", "标签名不能包含控制或不可见字符")
    val dup = existing.any { !it.isSystem && it.id != selfId && it.name.trim().equals(name, ignoreCase = true) }
    if (dup) throw TagRuleException("TAG_NAME_DUPLICATE", "已存在同名标签（不区分大小写）")
    return name
}

/** 新建标签前的数量检查：自有标签 ≤ 50（系统预置不计）。 */
fun requireCanCreateTag(existing: List<Tag>) {
    if (existing.count { !it.isSystem } >= TagLimits.PER_USER) {
        throw TagRuleException("TAG_LIMIT_EXCEEDED", "最多创建 ${TagLimits.PER_USER} 个标签")
    }
}

/** 每题标签 ≤ 10（按去重后的 id 计）。 */
fun requireTagCountPerMistake(tagIds: Collection<String>) {
    if (tagIds.toSet().size > TagLimits.PER_MISTAKE) {
        throw TagRuleException("TAG_LIMIT_PER_MISTAKE", "每道错题最多 ${TagLimits.PER_MISTAKE} 个标签")
    }
}

/** 标签使用计数（仅统计未删除错题）；默认不含归档错题，与后端“不含归档的统计”口径一致（契约未明示 mistake_count 是否含归档，本地以未归档为准）。 */
fun tagMistakeCounts(mistakes: List<Mistake>, includeArchived: Boolean = false): Map<String, Int> =
    mistakes.filter { includeArchived || !it.isArchived }.flatMap { it.tagIds.distinct() }.groupingBy { it }.eachCount()

private val TAG_ERROR_MESSAGES = mapOf(
    "TAG_NAME_INVALID" to "标签名无效：需 1-${TagLimits.NAME_MAX} 个字符，且不含控制/不可见字符",
    "TAG_NAME_DUPLICATE" to "已存在同名标签（不区分大小写）",
    "TAG_LIMIT_EXCEEDED" to "标签数量已达上限（${TagLimits.PER_USER} 个）",
    "TAG_LIMIT_PER_MISTAKE" to "每道错题最多 ${TagLimits.PER_MISTAKE} 个标签",
    "TAG_READONLY" to "系统预置标签不可修改或删除",
    "TAG_NOT_FOUND" to "标签不存在或已被删除",
    "BATCH_TOO_LARGE" to "一次最多处理 100 道错题",
    "VALIDATION_FAILED" to "数据校验未通过",
)

/** 标签/批量相关错误码 → 中文；未知码返回 null。 */
fun friendlyTagErrorMessage(code: String): String? = TAG_ERROR_MESSAGES[code]

/** 死信（同步失败条目）展示：按错误码给原因，旧数据（无错误码）给通用文案。 */
/** 批量操作结果摘要：成功/失败数，首个失败码转友好文案。 */
fun batchSummary(succeeded: Int, failed: Int, firstErrorCode: String?): String {
    val base = "成功 $succeeded 项" + if (failed > 0) "，失败 $failed 项" else ""
    val reason = firstErrorCode?.let { friendlyTagErrorMessage(it) }
    return if (failed > 0 && reason != null) "$base（$reason）" else base
}

fun deadMutationMessage(entityType: String, code: String): String {
    val what = when (entityType) {
        "tag" -> "标签"
        "mistake" -> "错题"
        else -> "数据"
    }
    val reason = friendlyTagErrorMessage(code) ?: friendlyOrgErrorMessage(code)
    return if (reason != null) "$what 同步失败：$reason" else "$what 同步失败"
}
