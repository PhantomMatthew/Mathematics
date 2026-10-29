package com.mathmistake.shared.ui

import com.mathmistake.shared.model.PracticeSet
import com.mathmistake.shared.model.PracticeSetPage

fun nextPracticeCursor(page: PracticeSetPage): String? = page.nextCursor.takeIf { page.hasMore }

fun appendPracticePage(current: List<PracticeSet>, page: PracticeSetPage): List<PracticeSet> {
    val known = current.mapTo(mutableSetOf()) { it.id }
    return current + page.items.filter { known.add(it.id) }
}

fun mergePracticeFirstPage(current: List<PracticeSet>, page: PracticeSetPage): List<PracticeSet> {
    val refreshed = page.items
    val firstPageIDs = refreshed.mapTo(mutableSetOf()) { it.id }
    return refreshed + current.filter { it.id !in firstPageIDs }
}
