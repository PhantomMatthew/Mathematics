package com.mathmistake.shared.ui

import com.mathmistake.shared.model.ClassStats
import com.mathmistake.shared.model.PracticeResultItem
import com.mathmistake.shared.model.PracticeSetResult
import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class PushAndPartialScoreTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun studentRoutes() {
        for (t in listOf("assignment.assigned", "assignment.due_soon", "assignment.nudge")) {
            val r = parsePushRoute(mapOf("type" to t, "route" to "/practice/sets/ps_1", "practice_set_id" to "ps_1", "class_id" to "c1"))
            assertEquals(PushRoute.PracticeSet("ps_1"), r)
        }
    }

    @Test
    fun teacherRouteAndDegrade() {
        val ok = mapOf("type" to "assignment.due_summary", "route" to "/classes/c1/assignments/a1", "class_id" to "c1", "assignment_id" to "a1")
        assertEquals(PushRoute.ClassAssignment("c1", "a1"), parsePushRoute(ok))
        assertEquals(PushRoute.ClassHome("c1"), parsePushRoute(ok - "assignment_id" + ("route" to "/classes/c1")))
        assertEquals(PushRoute.ClassHome("c1"), parsePushRoute(ok + ("assignment_id" to "../x") + ("route" to "/classes/c1/assignments/../x")))
        assertEquals(PushRoute.Home, parsePushRoute(mapOf("type" to "assignment.due_summary")))
        assertEquals(PushRoute.ClassHome("c1"), parsePushRoute(mapOf("type" to "assignment.assigned", "class_id" to "c1")))
        assertNull(parsePushRoute(mapOf("type" to "review.due")))
    }

    @Test
    fun partialVerdictAndFallback() {
        val partial = json.decodeFromString<PracticeResultItem>(
            """{"item_id":"i","seq":2,"is_correct":false,"score_ratio":0.5,"rubric":[{"point":"列式","awarded":true,"reason":"对"},{"point":"结果","awarded":false}]}""",
        )
        assertEquals(ResultVerdict.PARTIAL, resultVerdict(partial))
        assertEquals("部分正确 50%", verdictLabel(partial))
        assertTrue(verdictAccessibility(partial).contains("2 个得分点中得 1 个"))
        assertEquals(ResultVerdict.CORRECT, resultVerdict(partial.copy(scoreRatio = 0.9995)))
        assertEquals(ResultVerdict.WRONG, resultVerdict(partial.copy(scoreRatio = 0.0)))
        val legacy = json.decodeFromString<PracticeResultItem>("""{"item_id":"i","is_correct":true}""")
        assertEquals(ResultVerdict.CORRECT, resultVerdict(legacy))
        assertEquals(ResultVerdict.PENDING, resultVerdict(legacy.copy(isCorrect = null)))
    }

    @Test
    fun resultSummaryUsesEarnedTotalWhenPresent() {
        val r = json.decodeFromString<PracticeSetResult>(
            """{"set":{"id":"s","score":62.5},"earned":2.5,"total":4,"items":[{"item_id":"a","score_ratio":1},{"item_id":"b","score_ratio":0.5},{"item_id":"c","is_correct":false},{"item_id":"d"}]}""",
        )
        assertEquals("得分 62.5 · 得分 2.5/4 · 1 对 / 1 部分正确 / 1 错 · 1 题判分中", resultSummary(r))
        val old = json.decodeFromString<PracticeSetResult>("""{"set":{"id":"s"},"items":[]}""")
        assertEquals("得分 — · 0 对 / 0 错", resultSummary(old))
    }

    @Test
    fun snapshotNotice() {
        val s = json.decodeFromString<ClassStats>(
            """{"snapshot_at":"2026-10-29T03:00:00Z","min_tenure_days":7,"counts_rounded":true,"rounding_step":5}""",
        )
        assertEquals("数据截至 2026-10-29 03:00；仅统计入班满 7 天的成员；人数为近似值（按 5 取整）", statsSnapshotNotice(s))
        assertNull(statsSnapshotNotice(ClassStats()))
    }
}
