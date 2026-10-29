package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Mistake

data class MistakeFilter(
    val query: String = "",
    val subjectId: Int? = null,
    val knowledgePointId: Long? = null,
    val tagId: String? = null,
    val mastery: String? = null,
) {
    val isEmpty: Boolean
        get() = query.isBlank() && subjectId == null && knowledgePointId == null && tagId == null && mastery == null
}

fun filterMistakes(mistakes: List<Mistake>, filter: MistakeFilter): List<Mistake> {
    if (filter.isEmpty) return mistakes
    val query = filter.query.trim()
    return mistakes.filter { mistake ->
        (query.isEmpty() || mistake.content.stemText.contains(query, ignoreCase = true) ||
            mistake.content.analysis.contains(query, ignoreCase = true)) &&
            (filter.subjectId == null || mistake.subjectId == filter.subjectId) &&
            (filter.knowledgePointId == null || filter.knowledgePointId in mistake.kpIds) &&
            (filter.tagId == null || filter.tagId in mistake.tagIds) &&
            (filter.mastery == null || mistake.mastery == filter.mastery)
    }
}

fun filterMistakesByTag(mistakes: List<Mistake>, tagId: String?): List<Mistake> =
    filterMistakes(mistakes, MistakeFilter(tagId = tagId))
