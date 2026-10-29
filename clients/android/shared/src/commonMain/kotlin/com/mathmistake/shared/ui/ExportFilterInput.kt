package com.mathmistake.shared.ui

import com.mathmistake.shared.knowledge.KnowledgeNode
import com.mathmistake.shared.knowledge.SubjectTree
import com.mathmistake.shared.model.ExportFilters

/**
 * 导出创建表单的筛选输入纯逻辑（便于单测）：
 * 知识点树平铺 + 搜索过滤、yyyy-MM-dd 日期校验、ExportFilters 组装（全缺省 = null 不限制）。
 */

/** 导出知识点筛选选项（树平铺：id + 名称 + 层级 + 所属学科名，多选列表与搜索用）。 */
data class KpOption(
    val id: Long,
    val name: String,
    val level: Int,
    val subjectName: String,
)

/** 掌握度筛选选项（协议值 → 中文标签，顺序固定用于 chips 展示；多选）。 */
val EXPORT_MASTERY_OPTIONS: List<Pair<String, String>> = listOf(
    "UNMASTERED" to "未掌握",
    "REVIEWING" to "复习中",
    "MASTERED" to "已掌握",
)

/** 学科 → 知识点树平铺为选项列表（保持学科/树内排序；level 缺失按 0 处理）。 */
fun flattenKnowledgePoints(forest: List<SubjectTree>): List<KpOption> {
    val out = mutableListOf<KpOption>()
    for (tree in forest) {
        fun walk(node: KnowledgeNode) {
            out += KpOption(
                id = node.point.id,
                name = node.point.name,
                level = node.point.level ?: 0,
                subjectName = tree.subject.name,
            )
            node.children.forEach(::walk)
        }
        tree.roots.forEach(::walk)
    }
    return out
}

/** 知识点搜索过滤（空串 = 全部；名称忽略大小写包含匹配）。 */
fun filterKpOptions(options: List<KpOption>, query: String): List<KpOption> {
    val q = query.trim()
    return if (q.isEmpty()) options else options.filter { it.name.contains(q, ignoreCase = true) }
}

/** yyyy-MM-dd 严格校验（真实日历日期，含闰年；空串是否允许由调用方决定）。 */
fun isValidExportDate(text: String): Boolean {
    if (!DATE_PATTERN.matches(text)) return false
    val year = text.substring(0, 4).toInt()
    val month = text.substring(5, 7).toInt()
    val day = text.substring(8, 10).toInt()
    if (month !in 1..12) return false
    val leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    val daysInMonth = when (month) {
        2 -> if (leap) 29 else 28
        4, 6, 9, 11 -> 30
        else -> 31
    }
    return day in 1..daysInMonth
}

/**
 * 组装导出筛选（openapi.yaml ExportFilters，全可选）：
 * 空列表/空白日期 → null（不限制）；全部缺省时整体返回 null（请求不带 filters）。
 * 日期合法性由 isValidExportDate 在 UI 层把关，此处只做透传 + 空值归一。
 */
fun buildExportFilters(
    subjectId: Int?,
    kpIds: List<Long>,
    mastery: List<String>,
    dateFrom: String,
    dateTo: String,
): ExportFilters? {
    val filters = ExportFilters(
        subjectId = subjectId,
        kpIds = kpIds.ifEmpty { null },
        mastery = mastery.ifEmpty { null },
        dateFrom = dateFrom.ifBlank { null },
        dateTo = dateTo.ifBlank { null },
    )
    val allEmpty = filters.subjectId == null && filters.kpIds == null &&
        filters.mastery == null && filters.dateFrom == null && filters.dateTo == null
    return if (allEmpty) null else filters
}

private val DATE_PATTERN = Regex("""\d{4}-\d{2}-\d{2}""")
