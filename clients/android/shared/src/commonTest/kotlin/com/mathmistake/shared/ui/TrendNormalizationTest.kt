package com.mathmistake.shared.ui

import com.mathmistake.shared.model.TrendPoint
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class TrendNormalizationTest {
    @Test
    fun emptySeriesHaveSafeMaximum() {
        val normalized = normalizeTrend(emptyList())

        assertEquals(1, normalized.maximum)
        assertTrue(normalized.newMistakes.isEmpty())
        assertTrue(normalized.reviewed.isEmpty())
        assertTrue(normalized.mastered.isEmpty())
    }

    @Test
    fun allZeroSeriesDoNotDivideByZero() {
        val normalized = normalizeTrend(listOf(TrendPoint(date = "2026-10-26")))

        assertEquals(1, normalized.maximum)
        assertEquals(listOf(0f), normalized.newMistakes)
        assertEquals(listOf(0f), normalized.reviewed)
        assertEquals(listOf(0f), normalized.mastered)
    }

    @Test
    fun everySeriesUsesSharedMaximum() {
        val normalized = normalizeTrend(
            listOf(
                TrendPoint(date = "2026-10-25", newMistakes = 2, reviewed = 8, mastered = 1),
                TrendPoint(date = "2026-10-26", newMistakes = 4, reviewed = 0, mastered = 2),
            ),
        )

        assertEquals(8, normalized.maximum)
        assertEquals(listOf(0.25f, 0.5f), normalized.newMistakes)
        assertEquals(listOf(1f, 0f), normalized.reviewed)
        assertEquals(listOf(0.125f, 0.25f), normalized.mastered)
    }
}
