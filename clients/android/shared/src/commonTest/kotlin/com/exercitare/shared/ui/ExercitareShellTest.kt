package com.exercitare.shared.ui

import com.exercitare.shared.model.Mistake
import com.exercitare.shared.model.StatsOverview
import com.exercitare.shared.model.StatsSnapshot
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ExercitareShellTest {
    @Test
    fun navigationContainsSixMobileDestinationsAndFourteenUniqueWideDestinations() {
        assertEquals(6, exercitareMobileScreens.size)
        assertEquals(14, exercitareWideScreens.size)
        assertEquals(14, exercitareWideScreens.toSet().size)
        assertTrue(exercitareWideScreens.containsAll(exercitareMobileScreens - Screen.More))
        assertFalse(Screen.Export in exercitareWideScreens)
    }

    @Test
    fun homeMasteryUsesOnlineSnapshotOrLocalMistakes() {
        val items = listOf(
            Mistake(id = "1", mastery = "MASTERED"),
            Mistake(id = "2", mastery = "REVIEWING"),
            Mistake(id = "3", mastery = "UNMASTERED"),
            Mistake(id = "4", mastery = "MASTERED"),
        )
        assertEquals(50, exercitareMasteryPercent(items, null))
        assertEquals(
            42,
            exercitareMasteryPercent(
                items,
                StatsSnapshot(StatsOverview(masteryRate = 0.424)),
            ),
        )
        assertEquals(0, exercitareMasteryPercent(emptyList(), null))
    }
}
