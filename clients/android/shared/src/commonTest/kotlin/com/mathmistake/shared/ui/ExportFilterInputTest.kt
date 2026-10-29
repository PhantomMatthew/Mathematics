package com.mathmistake.shared.ui

import com.mathmistake.shared.knowledge.KnowledgeNode
import com.mathmistake.shared.knowledge.SubjectTree
import com.mathmistake.shared.model.ExportFilters
import com.mathmistake.shared.model.KnowledgePoint
import com.mathmistake.shared.model.Subject
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** 导出筛选输入纯逻辑：知识点平铺/搜索、yyyy-MM-dd 校验、ExportFilters 组装。 */
class ExportFilterInputTest {

    private val forest = listOf(
        SubjectTree(
            subject = Subject(id = 1, name = "数学"),
            roots = listOf(
                KnowledgeNode(
                    point = KnowledgePoint(id = 10, subjectId = 1, name = "函数", level = 1),
                    children = listOf(
                        KnowledgeNode(KnowledgePoint(id = 11, subjectId = 1, parentId = 10, name = "二次函数", level = 2)),
                    ),
                ),
                KnowledgeNode(KnowledgePoint(id = 12, subjectId = 1, name = "几何", level = 1)),
            ),
        ),
    )

    @Test
    fun flattenKnowledgePointsKeepsTreeOrderAndSubjectName() {
        val options = flattenKnowledgePoints(forest)

        assertEquals(listOf(10L, 11L, 12L), options.map { it.id }, "保持学科/树内排序（先序展开）")
        assertEquals(listOf("函数", "二次函数", "几何"), options.map { it.name })
        assertEquals(listOf(1, 2, 1), options.map { it.level })
        assertEquals(listOf("数学", "数学", "数学"), options.map { it.subjectName })
    }

    @Test
    fun filterKpOptionsBlankKeepsAllAndQueryMatchesCaseInsensitive() {
        val options = flattenKnowledgePoints(forest)

        assertEquals(3, filterKpOptions(options, "").size, "空串 = 全部")
        assertEquals(3, filterKpOptions(options, "  ").size, "空白串 = 全部")
        assertEquals(listOf(10L, 11L), filterKpOptions(options, "函数").map { it.id })
        assertEquals(listOf(11L), filterKpOptions(options, "二次").map { it.id })
        assertEquals(emptyList(), filterKpOptions(options, "不存在").map { it.id })
    }

    @Test
    fun isValidExportDateStrictYmd() {
        assertTrue(isValidExportDate("2026-10-11"))
        assertTrue(isValidExportDate("2024-02-29"), "闰年 2/29 合法")
        assertFalse(isValidExportDate("2026-02-29"), "平年 2/29 非法")
        assertFalse(isValidExportDate("2026-13-01"))
        assertFalse(isValidExportDate("2026-00-10"))
        assertFalse(isValidExportDate("2026-04-31"))
        assertFalse(isValidExportDate("2026-1-1"), "必须零填充")
        assertFalse(isValidExportDate("2026/10/11"))
        assertFalse(isValidExportDate(""))
        assertFalse(isValidExportDate("2026-10-11 "))
    }

    @Test
    fun buildExportFiltersAllEmptyYieldsNull() {
        assertNull(buildExportFilters(null, emptyList(), emptyList(), "", "  "), "全缺省 = 不带 filters 不限制")
    }

    @Test
    fun buildExportFiltersNormalizesEmptyAndPassesValuesThrough() {
        // 仅学科
        assertEquals(
            ExportFilters(subjectId = 1),
            buildExportFilters(1, emptyList(), emptyList(), "", ""),
        )
        // 全量参数透传
        assertEquals(
            ExportFilters(
                subjectId = 2,
                kpIds = listOf(10L, 11L),
                mastery = listOf("UNMASTERED", "REVIEWING"),
                dateFrom = "2026-09-01",
                dateTo = "2026-10-11",
            ),
            buildExportFilters(2, listOf(10L, 11L), listOf("UNMASTERED", "REVIEWING"), "2026-09-01", "2026-10-11"),
        )
        // 空白日期归一为 null
        assertEquals(
            ExportFilters(dateTo = "2026-10-11"),
            buildExportFilters(null, emptyList(), emptyList(), "", "2026-10-11"),
        )
    }
}
