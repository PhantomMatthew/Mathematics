package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.model.StatsOverview
import com.mathmistake.shared.model.StatsSnapshot
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ZhiyueShellTest {
    @Test
    fun navigationContainsSixMobileDestinationsAndFourteenUniqueWideDestinations() {
        assertEquals(6, zhiyueMobileScreens.size)
        assertEquals(14, zhiyueWideScreens.size)
        assertEquals(14, zhiyueWideScreens.toSet().size)
        assertTrue(zhiyueWideScreens.containsAll(zhiyueMobileScreens - Screen.More))
        assertFalse(Screen.Export in zhiyueWideScreens)
    }

    @Test
    fun homeMasteryUsesOnlineSnapshotOrLocalMistakes() {
        val items = listOf(
            Mistake(id = "1", mastery = "MASTERED"),
            Mistake(id = "2", mastery = "REVIEWING"),
            Mistake(id = "3", mastery = "UNMASTERED"),
            Mistake(id = "4", mastery = "MASTERED"),
        )
        assertEquals(50, zhiyueMasteryPercent(items, null))
        assertEquals(
            42,
            zhiyueMasteryPercent(
                items,
                StatsSnapshot(StatsOverview(masteryRate = 0.424)),
            ),
        )
        assertEquals(0, zhiyueMasteryPercent(emptyList(), null))
    }
}
