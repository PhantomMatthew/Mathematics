package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.model.MistakeContent
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class MistakeFilterTest {
    private val first = Mistake(
        id = "m1",
        subjectId = 1,
        content = MistakeContent(stemText = "Quadratic Equation", analysis = "使用求根公式"),
        mastery = "REVIEWING",
        tagIds = listOf("t1"),
        kpIds = listOf(11),
    )
    private val second = Mistake(
        id = "m2",
        subjectId = 2,
        content = MistakeContent(stemText = "几何", analysis = "Quadratic 背景"),
        mastery = "MASTERED",
        tagIds = listOf("t1"),
        kpIds = listOf(11),
    )
    private val mistakes = listOf(first, second)

    @Test
    fun emptyFilterKeepsAllAndQuerySearchesStemAndAnalysis() {
        assertEquals(mistakes, filterMistakes(mistakes, MistakeFilter()))
        assertEquals(listOf("m1", "m2"), filterMistakes(mistakes, MistakeFilter(query = " quadratic ")).map { it.id })
        assertEquals(listOf("m1"), filterMistakes(mistakes, MistakeFilter(query = "求根")).map { it.id })
    }

    @Test
    fun allConditionsAreCombinedWithAnd() {
        val filter = MistakeFilter(subjectId = 1, knowledgePointId = 11, tagId = "t1", mastery = "REVIEWING")
        assertEquals(listOf("m1"), filterMistakes(mistakes, filter).map { it.id })
        assertTrue(filterMistakes(mistakes, filter.copy(mastery = "MASTERED")).isEmpty())
        assertTrue(filterMistakes(mistakes, filter.copy(knowledgePointId = 12)).isEmpty())
        assertTrue(filterMistakes(mistakes, filter.copy(tagId = "missing")).isEmpty())
    }
}
