package com.mathmistake.shared.knowledge

import com.mathmistake.shared.model.KnowledgePoint
import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.model.Subject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

/**
 * 知识图谱纯函数单测（语义对齐 iOS GRDBLocalStore+Queries.swift）：
 * buildForest 树组装（sort_order 排序、父节点宽松兜底）+ overlayStats 本地染色。
 */
class KnowledgeTreeTest {

    private fun kp(id: Long, subjectId: Int, parentId: Long? = null, sortOrder: Int? = null, level: Int = 3) =
        KnowledgePoint(id = id, subjectId = subjectId, parentId = parentId, name = "kp$id", level = level, sortOrder = sortOrder)

    @Test
    fun buildForestGroupsBySubjectAndSortsBySortOrder() {
        val subjects = listOf(
            Subject(id = 2, name = "物理", sortOrder = 2),
            Subject(id = 1, name = "数学", sortOrder = 1),
        )
        val points = listOf(
            kp(12, subjectId = 1, parentId = 11, sortOrder = 2),
            kp(11, subjectId = 1, sortOrder = 1, level = 1),
            kp(13, subjectId = 1, parentId = 11, sortOrder = 1),
            kp(21, subjectId = 2, level = 1),
        )

        val forest = buildForest(subjects, points)

        assertEquals(listOf(1, 2), forest.map { it.subject.id }, "学科按 sort_order 排序")
        val math = forest[0]
        assertEquals(listOf(11L), math.roots.map { it.point.id })
        assertEquals(listOf(13L, 12L), math.roots[0].children.map { it.point.id }, "子节点按 sort_order 排序")
        assertEquals(listOf(21L), forest[1].roots.map { it.point.id })
    }

    @Test
    fun buildForestOrphansFallBackToRoots() {
        val subjects = listOf(Subject(id = 1, name = "数学"))
        val points = listOf(
            kp(31, subjectId = 1, parentId = 999), // 父节点缺失
            kp(32, subjectId = 1, parentId = 21), // 父节点属于其他学科（此处 21 不在列表，同缺失）
            kp(11, subjectId = 1, level = 1),
        )

        val roots = buildForest(subjects, points).single().roots

        assertEquals(listOf(11L, 31L, 32L), roots.sortedBy { it.point.id }.map { it.point.id }, "孤儿点挂到顶级（§10 宽松兜底）")
    }

    @Test
    fun overlayStatsCountsMistakesAndUnmasteredPerKp() {
        val mistakes = listOf(
            Mistake(id = "m1", kpIds = listOf(11, 12), mastery = "UNMASTERED"),
            Mistake(id = "m2", kpIds = listOf(11), mastery = "REVIEWING"),
            Mistake(id = "m3", kpIds = listOf(11), mastery = "MASTERED"),
            Mistake(id = "m4"), // 无 kp_ids：不计入
        )

        val stats = overlayStats(mistakes)

        assertEquals(KnowledgeOverlayStat(mistakeCount = 3, unmasteredCount = 2), stats[11])
        assertEquals(KnowledgeOverlayStat(mistakeCount = 1, unmasteredCount = 1), stats[12])
        assertEquals(2, stats.size, "无 kp_ids 的错题不产生染色")
    }

    @Test
    fun overlayStatsEmptyForNoMistakes() {
        assertEquals(emptyMap(), overlayStats(emptyList()))
    }

    @Test
    fun buildForestEmptyForNoSubjects() {
        assertEquals(emptyList(), buildForest(emptyList(), listOf(kp(1, subjectId = 1))))
    }

    @Test
    fun overlayStatsAllMasteredHasZeroUnmastered() {
        val stats = overlayStats(listOf(Mistake(id = "m1", kpIds = listOf(11), mastery = "MASTERED")))
        assertEquals(0, stats[11]!!.unmasteredCount)
        assertEquals(1, stats[11]!!.mistakeCount)
        assertNull(stats[999])
    }
}
