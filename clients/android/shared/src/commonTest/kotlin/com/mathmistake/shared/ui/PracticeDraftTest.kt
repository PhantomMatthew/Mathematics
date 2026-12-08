package com.mathmistake.shared.ui

import com.mathmistake.shared.model.PracticeItemView
import com.mathmistake.shared.model.PracticeProblemView
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertNull

/**
 * PracticeDraft 作答状态单测（纯 Kotlin 虚拟时钟）：
 * 切题计时结算、回看累加、导出交卷列表（顺序按传入 items）、attempt_id 幂等锚点。
 */
class PracticeDraftTest {

    private class FakeClock(var now: Long = 0) {
        fun advance(ms: Long) {
            now += ms
        }
    }

    private class FakeIds {
        var next = 0
        fun generate(): String = "00000000-0000-4000-8000-${(next++).toString().padStart(12, '0')}"
    }

    private fun item(id: String, seq: Int) = PracticeItemView(
        itemId = id,
        seq = seq,
        problem = PracticeProblemView(id = "p-$id", stemText = "题干$id"),
    )

    @Test
    fun focusSettlesPreviousItemDuration() {
        val clock = FakeClock()
        val draft = PracticeDraft(nowMs = { clock.now })
        val items = listOf(item("i1", 1), item("i2", 2))

        draft.focus("i1")
        clock.advance(4_000)
        draft.focus("i2") // 切题结算 i1 的 4s
        clock.advance(9_000)
        draft.answer("i1", "A")
        draft.answer("i2", "B")

        val answers = draft.export(items)
        assertEquals(2, answers.size)
        assertEquals("A", answers[0].userAnswer)
        assertEquals(4_000, answers[0].durationMs, "i1 停留 4s")
        assertEquals("B", answers[1].userAnswer)
        assertEquals(9_000, answers[1].durationMs, "i2 停留至交卷结算 9s")
    }

    @Test
    fun revisitingItemAccumulatesDurations() {
        val clock = FakeClock()
        val draft = PracticeDraft(nowMs = { clock.now })
        val items = listOf(item("i1", 1), item("i2", 2))

        draft.focus("i1")
        clock.advance(3_000)
        draft.focus("i2")
        clock.advance(2_000)
        draft.focus("i1") // 回看 i1
        clock.advance(1_500)

        val answers = draft.export(items)
        assertEquals(4_500, answers[0].durationMs, "回看同一题时长应累加（3s + 1.5s）")
        assertEquals(2_000, answers[1].durationMs)
    }

    @Test
    fun unansweredItemsExportEmptyAnswerAndZeroDuration() {
        val clock = FakeClock()
        val draft = PracticeDraft(nowMs = { clock.now })
        val items = listOf(item("i1", 1), item("i2", 2), item("i3", 3))

        draft.focus("i1")
        draft.answer("i1", "A")
        clock.advance(1_000)

        val answers = draft.export(items)
        assertEquals("", answers[1].userAnswer, "未作答题导出空串")
        assertEquals(0, answers[1].durationMs)
        assertEquals(1, draft.answeredCount, "只统计非空答案")
    }

    @Test
    fun firstNonBlankAnswerGeneratesAttemptIdAndKeepsItStable() {
        val clock = FakeClock()
        val ids = FakeIds()
        val draft = PracticeDraft(nowMs = { clock.now }, newAttemptId = ids::generate)
        val items = listOf(item("i1", 1), item("i2", 2), item("i3", 3))

        draft.answer("i1", "A")
        draft.answer("i2", "开放作答")
        draft.answer("i2", "改后的作答") // 覆盖答案不重新生成 id

        val first = draft.export(items)
        assertEquals("00000000-0000-4000-8000-000000000000", first[0].attemptId)
        assertEquals("00000000-0000-4000-8000-000000000001", first[1].attemptId)
        assertEquals("00000000-0000-4000-8000-000000000002", first[2].attemptId, "未作答题交卷时补生成")
        assertEquals(3, ids.next, "改答案不消耗新 id")

        val second = draft.export(items) // 重试交卷再次组装，id 必须不变
        assertEquals(first[0].attemptId, second[0].attemptId, "多次 export 同一题 id 稳定")
        assertEquals(first[1].attemptId, second[1].attemptId)
        assertEquals(first[2].attemptId, second[2].attemptId, "留空题重试不产生第二条作答")
        assertNotEquals(first[0].attemptId, first[1].attemptId, "不同题目 id 不同")
    }

    @Test
    fun blankAnswerGetsAttemptIdOnlyOnExport() {
        val clock = FakeClock()
        val ids = FakeIds()
        val draft = PracticeDraft(nowMs = { clock.now }, newAttemptId = ids::generate)
        val items = listOf(item("i1", 1))

        draft.answer("i1", "   ") // 空白不算作答
        assertEquals(0, ids.next, "空白答案在交卷前不生成 attempt_id")
        assertEquals("00000000-0000-4000-8000-000000000000", draft.export(items)[0].attemptId)

        draft.answer("i1", "B") // 之后真正作答沿用同一 id
        assertEquals("00000000-0000-4000-8000-000000000000", draft.export(items)[0].attemptId)
        assertEquals(1, ids.next)
    }
}
