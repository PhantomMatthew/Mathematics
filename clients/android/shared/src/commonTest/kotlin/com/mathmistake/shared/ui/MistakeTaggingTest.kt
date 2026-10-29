package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Mistake
import kotlin.test.Test
import kotlin.test.assertEquals

/** 错题列表标签筛选（filterMistakesByTag 纯函数）：单选 chip 本地过滤 tag_ids。 */
class MistakeTaggingTest {

    @Test
    fun nullFilterKeepsAll() {
        val mistakes = listOf(mistake("m1", "t1"), mistake("m2"))

        assertEquals(listOf("m1", "m2"), filterMistakesByTag(mistakes, null).map { it.id })
    }

    @Test
    fun filterKeepsOnlyMistakesContainingTag() {
        val mistakes = listOf(
            mistake("m1", "t1"),
            mistake("m2", "t1", "t2"),
            mistake("m3", "t2"),
            mistake("m4"), // 未打标
        )

        assertEquals(listOf("m1", "m2"), filterMistakesByTag(mistakes, "t1").map { it.id })
        assertEquals(listOf("m2", "m3"), filterMistakesByTag(mistakes, "t2").map { it.id })
    }

    @Test
    fun unknownOrDeletedTagFiltersToEmpty() {
        val mistakes = listOf(mistake("m1", "t-gone")) // 标签已删，残留引用

        assertEquals(emptyList(), filterMistakesByTag(mistakes, "t-other").map { it.id })
        // 残留 id 仍可被其自身筛出（本地过滤语义忠实于 tag_ids）
        assertEquals(listOf("m1"), filterMistakesByTag(mistakes, "t-gone").map { it.id })
    }

    private fun mistake(id: String, vararg tagIds: String) = Mistake(id = id, tagIds = tagIds.toList())
}
