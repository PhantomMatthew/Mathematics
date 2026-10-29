package com.mathmistake.shared.ui

import com.mathmistake.shared.model.PracticeSet
import com.mathmistake.shared.model.PracticeSetPage
import com.mathmistake.shared.model.PracticeSetStatus
import kotlin.test.Test
import kotlin.test.assertEquals

class PracticeHistoryTest {
    private fun set(id: String, status: String = PracticeSetStatus.READY) =
        PracticeSet(id = id, status = status)

    @Test
    fun appendDeduplicatesPagesInStableOrder() {
        val current = listOf(set("s1"), set("s2"))
        val page = PracticeSetPage(items = listOf(set("s2"), set("s3")), nextCursor = "c3", hasMore = true)

        val merged = appendPracticePage(current, page)

        assertEquals(listOf("s1", "s2", "s3"), merged.map { it.id })
    }

    @Test
    fun firstPageRefreshUpdatesRowsAndPreservesLoadedHistory() {
        val current = listOf(set("s1"), set("s2"), set("s3"))
        val page = PracticeSetPage(
            items = listOf(set("s1", PracticeSetStatus.FINISHED), set("new")),
            nextCursor = null,
            hasMore = false,
        )

        val merged = mergePracticeFirstPage(current, page)

        assertEquals(listOf("s1", "new", "s2", "s3"), merged.map { it.id })
        assertEquals(PracticeSetStatus.FINISHED, merged.single { it.id == "s1" }.status)
    }

    @Test
    fun lastPageHasNoNextCursor() {
        val page = PracticeSetPage(items = listOf(set("s3")), nextCursor = null, hasMore = false)

        assertEquals(null, nextPracticeCursor(page))
        assertEquals("c4", nextPracticeCursor(page.copy(nextCursor = "c4", hasMore = true)))
        assertEquals(listOf("s1", "s3"), appendPracticePage(listOf(set("s1")), page).map { it.id })
    }
}
