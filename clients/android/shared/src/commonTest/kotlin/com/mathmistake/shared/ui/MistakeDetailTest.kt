package com.mathmistake.shared.ui

import com.mathmistake.shared.knowledge.KnowledgeNode
import com.mathmistake.shared.knowledge.SubjectTree
import com.mathmistake.shared.model.KnowledgePoint
import com.mathmistake.shared.model.Subject
import kotlin.test.Test
import kotlin.test.assertEquals

/** 错题详情展示组装纯函数：kpNameMap / masteryLabel / difficultyLabel。 */
class MistakeDetailTest {

    @Test
    fun kpNameMapFlattensForestAcrossSubjects() {
        val forest = listOf(
            SubjectTree(
                subject = Subject(id = 1, name = "数学"),
                roots = listOf(
                    KnowledgeNode(
                        point = KnowledgePoint(id = 10, subjectId = 1, name = "函数", level = 1),
                        children = listOf(
                            KnowledgeNode(KnowledgePoint(id = 11, subjectId = 1, parentId = 10, name = "一次函数", level = 2)),
                        ),
                    ),
                ),
            ),
            SubjectTree(
                subject = Subject(id = 2, name = "物理"),
                roots = listOf(KnowledgeNode(KnowledgePoint(id = 20, subjectId = 2, name = "力学", level = 1))),
            ),
        )

        val map = kpNameMap(forest)

        assertEquals(mapOf(10L to "函数", 11L to "一次函数", 20L to "力学"), map, "树形展开为 id→名称平铺映射")
    }

    @Test
    fun kpNameMapEmptyForestYieldsEmptyMap() {
        assertEquals(emptyMap(), kpNameMap(emptyList()))
    }

    @Test
    fun masteryLabelMapsKnownValuesAndFallsBack() {
        assertEquals("未掌握", masteryLabel("UNMASTERED"))
        assertEquals("复习中", masteryLabel("REVIEWING"))
        assertEquals("已掌握", masteryLabel("MASTERED"))
        assertEquals("SOME_NEW", masteryLabel("SOME_NEW"), "未知值原样展示（宽松兜底，§10）")
        assertEquals("—", masteryLabel(""), "空串回退占位符")
    }

    @Test
    fun difficultyLabelRendersStars() {
        assertEquals("未设置", difficultyLabel(0))
        assertEquals("★", difficultyLabel(1))
        assertEquals("★★★★★", difficultyLabel(5))
        assertEquals("未设置", difficultyLabel(6), "越界值按未设置兜底")
    }
}
