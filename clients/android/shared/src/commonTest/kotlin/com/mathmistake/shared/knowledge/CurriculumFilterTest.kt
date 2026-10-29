package com.mathmistake.shared.knowledge

import com.mathmistake.shared.model.KnowledgePoint
import com.mathmistake.shared.model.Subject
import kotlin.test.Test
import kotlin.test.assertEquals

class CurriculumFilterTest {
    private fun kp(id: Long, subject: Int, cur: Int?) =
        KnowledgePoint(id = id, subjectId = subject, name = "k$id", level = 3, curriculumId = cur)

    private val points = listOf(kp(1, 1, 10), kp(2, 1, 11), kp(3, 2, 20), kp(4, 1, null))

    @Test
    fun noSelectionKeepsEverything() {
        assertEquals(listOf(1L, 2L, 3L, 4L), filterByCurriculum(points, emptyMap()).map { it.id })
    }

    @Test
    fun selectionFiltersOnlyItsSubject() {
        assertEquals(listOf(1L, 3L), filterByCurriculum(points, mapOf(1 to 10)).map { it.id })
    }

    @Test
    fun emptyResultFallsBackToAllOfThatSubject() {
        assertEquals(listOf(1L, 2L, 3L, 4L), filterByCurriculum(points, mapOf(1 to 99)).map { it.id })
    }

    @Test
    fun forestUsesSelection() {
        val forest = buildForest(listOf(Subject(1, "数学"), Subject(2, "物理")), points, mapOf(1 to 11))
        assertEquals(listOf(2L), forest.first { it.subject.id == 1 }.roots.map { it.point.id })
    }
}
