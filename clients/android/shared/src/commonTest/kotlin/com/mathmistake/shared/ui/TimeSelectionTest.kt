package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Mistake
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

class TimeSelectionTest {
    private val cst = 8 * 3600

    @Test
    fun localDateTimeCombinesPickerDateWithDeviceOffset() {
        // 2026-01-02 UTC 零点（日期选择器输出）+ 本地 09:30 @UTC+8 → 2026-01-02T01:30:00Z
        val dateMillis = 1_767_312_000_000L
        val epoch = localDateTimeToEpochSec(dateMillis, 9, 30, cst)
        assertEquals("2026-01-02T01:30:00Z", com.mathmistake.shared.time.UtcTime.formatEpochSec(epoch))
        assertEquals("2026-01-02 09:30", formatLocalDateTime(epoch, cst))
    }

    @Test
    fun dueMustBeStrictlyAfterNow() {
        assertNotNull(validateDueEpoch(100, 100))
        assertNotNull(validateDueEpoch(99, 100))
        assertNull(validateDueEpoch(101, 100))
    }

    @Test
    fun createdRangeIsHalfOpenAndInclusiveOfEndDay() {
        val start = 1_767_312_000_000L // 2026-01-02
        val end = 1_767_398_400_000L // 2026-01-03
        val (from, to) = createdRangeBounds(start, end, cst)
        assertEquals("2026-01-01T16:00:00Z", from)
        assertEquals("2026-01-03T16:00:00Z", to)

        val inside = Mistake(id = "a", createdAt = "2026-01-03T15:59:59Z")
        val onEdge = Mistake(id = "b", createdAt = "2026-01-03T16:00:00Z")
        val before = Mistake(id = "c", createdAt = "2026-01-01T15:59:59Z")
        val r = filterMistakes(listOf(inside, onEdge, before), MistakeFilter(createdFrom = from, createdTo = to))
        assertEquals(listOf("a"), r.map { it.id })
        assertEquals(Pair(null, null), createdRangeBounds(null, null, cst))
    }

    @Test
    fun rangeComposesWithSearchTagAndArchive() {
        val (from, to) = createdRangeBounds(1_767_312_000_000L, 1_767_312_000_000L, 0)
        val ms = listOf(
            Mistake(id = "hit", tagIds = listOf("t"), createdAt = "2026-01-02T10:00:00Z", content = com.mathmistake.shared.model.MistakeContent(stemText = "二次函数")),
            Mistake(id = "archived", tagIds = listOf("t"), createdAt = "2026-01-02T10:00:00Z", archivedAt = "2026-01-05T00:00:00Z", content = com.mathmistake.shared.model.MistakeContent(stemText = "二次函数")),
            Mistake(id = "other-day", tagIds = listOf("t"), createdAt = "2026-01-05T10:00:00Z", content = com.mathmistake.shared.model.MistakeContent(stemText = "二次函数")),
            Mistake(id = "no-tag", createdAt = "2026-01-02T10:00:00Z", content = com.mathmistake.shared.model.MistakeContent(stemText = "二次函数")),
        )
        val f = MistakeFilter(query = "二次", tagIds = setOf("t"), createdFrom = from, createdTo = to)
        assertEquals(listOf("hit"), filterMistakes(ms, f).map { it.id })
    }

    @Test
    fun manualPickHidesArchivedUnlessShownOrAlreadySelected() {
        val ms = listOf(Mistake(id = "a"), Mistake(id = "z", archivedAt = "2026-01-05T00:00:00Z"))
        assertEquals(listOf("a"), manualPickCandidates(ms, false, emptySet()).map { it.id })
        assertEquals(listOf("a", "z"), manualPickCandidates(ms, true, emptySet()).map { it.id })
        assertEquals(listOf("a", "z"), manualPickCandidates(ms, false, setOf("z")).map { it.id })
    }

    @Test
    fun tagCountsDefaultToUnarchivedOnly() {
        val ms = listOf(
            Mistake(id = "a", tagIds = listOf("t")),
            Mistake(id = "b", tagIds = listOf("t"), archivedAt = "2026-01-05T00:00:00Z"),
        )
        assertEquals(1, tagMistakeCounts(ms)["t"])
        assertEquals(2, tagMistakeCounts(ms, includeArchived = true)["t"])
    }
}
