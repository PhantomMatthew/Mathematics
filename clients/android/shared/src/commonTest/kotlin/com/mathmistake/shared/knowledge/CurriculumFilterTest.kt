package com.mathmistake.shared.knowledge

import com.mathmistake.shared.model.KnowledgePoint
import com.mathmistake.shared.model.Subject
import com.mathmistake.shared.model.Curriculum
import kotlin.test.Test
import kotlin.test.assertEquals

class CurriculumFilterTest {
    @Test
    fun stagesRetainSavedJuniorSelectionAndUnknownsUnderAll() {
        val curricula = listOf(
            Curriculum(10, 1, "junior-rjb", "旧初中", stage = "junior"),
            Curriculum(11, 1, "primary-framework", "小学待审核", stage = "primary"),
            Curriculum(12, 1, "senior-framework", "高中待审核", stage = "senior"),
            Curriculum(13, 1, name = "未知", stage = "future"),
        )
        val selections = mapOf(1 to 10)
        for ((stage, expected) in listOf(
            CurriculumStage.PRIMARY to listOf(10, 11),
            CurriculumStage.JUNIOR to listOf(10),
            CurriculumStage.SENIOR to listOf(10, 12),
            CurriculumStage.ALL to listOf(10, 11, 12, 13),
        )) {
            assertEquals(expected, stage.options(curricula, selections[1]).map { it.id })
            assertEquals(mapOf(1 to 10), selections)
        }
        for (grade in 1..12) {
            assertEquals(when (grade) {
                in 1..6 -> CurriculumStage.PRIMARY
                in 7..9 -> CurriculumStage.JUNIOR
                else -> CurriculumStage.SENIOR
            }, CurriculumStage.forGrade(grade))
        }
        for (grade in listOf(null, -1, 0, 13)) assertEquals(CurriculumStage.ALL, CurriculumStage.forGrade(grade))
        assertEquals("学段未知", CurriculumStage.stageLabel("future"))
        val frameworkPoints = curricula.take(3).map { kp(it.id.toLong(), 1, it.id) }
        for (curriculum in curricula.take(3)) {
            assertEquals(listOf(curriculum.id.toLong()),
                buildForest(listOf(Subject(1, "数学")), frameworkPoints, mapOf(1 to curriculum.id)).single().roots.map { it.point.id })
        }
    }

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
