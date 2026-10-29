package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Mistake

data class MistakeFilter(
    val query: String = "",
    val subjectId: Int? = null,
    val knowledgePointId: Long? = null,
    val tagId: String? = null,
    val mastery: String? = null,
    /** 多标签 AND（≤10）。 */
    val tagIds: Set<String> = emptySet(),
    val archived: ArchiveMode = ArchiveMode.EXCLUDE,
    /** RFC3339 UTC，区间 [from, to)。 */
    val createdFrom: String? = null,
    val createdTo: String? = null,
    /** 知识点 id → 名称，供搜索匹配知识点名。 */
    val kpNames: Map<Long, String> = emptyMap(),
) {
    val isEmpty: Boolean
        get() = query.isBlank() && subjectId == null && knowledgePointId == null && tagId == null &&
            mastery == null && tagIds.isEmpty() && archived == ArchiveMode.EXCLUDE &&
            createdFrom == null && createdTo == null
}

enum class ArchiveMode { EXCLUDE, ONLY, INCLUDE }

const val SEARCH_QUERY_MAX = 50

fun filterMistakes(mistakes: List<Mistake>, filter: MistakeFilter): List<Mistake> {
    // 默认（排除归档）下无归档数据时与旧行为一致
    if (filter.isEmpty && mistakes.none { it.isArchived }) return mistakes
    val query = filter.query.trim().take(SEARCH_QUERY_MAX)
    return mistakes.filter { mistake ->
        val c = mistake.content
        (query.isEmpty() ||
            c.stemText.contains(query, ignoreCase = true) ||
            c.stemLatex.contains(query, ignoreCase = true) ||
            c.analysis.contains(query, ignoreCase = true) ||
            c.myAnswer.contains(query, ignoreCase = true) ||
            mistake.kpIds.any { filter.kpNames[it]?.contains(query, ignoreCase = true) == true }) &&
            (filter.subjectId == null || mistake.subjectId == filter.subjectId) &&
            (filter.knowledgePointId == null || filter.knowledgePointId in mistake.kpIds) &&
            (filter.tagId == null || filter.tagId in mistake.tagIds) &&
            mistake.tagIds.containsAll(filter.tagIds) &&
            (filter.mastery == null || mistake.mastery == filter.mastery) &&
            (filter.createdFrom == null || mistake.createdAt >= filter.createdFrom) &&
            (filter.createdTo == null || mistake.createdAt < filter.createdTo) &&
            when (filter.archived) {
                ArchiveMode.EXCLUDE -> !mistake.isArchived
                ArchiveMode.ONLY -> mistake.isArchived
                ArchiveMode.INCLUDE -> true
            }
    }
}

fun filterMistakesByTag(mistakes: List<Mistake>, tagId: String?): List<Mistake> =
    filterMistakes(mistakes, MistakeFilter(tagId = tagId))
