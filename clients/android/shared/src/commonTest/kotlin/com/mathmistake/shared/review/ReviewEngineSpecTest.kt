package com.mathmistake.shared.review

import com.mathmistake.shared.loadSpecJson
import com.mathmistake.shared.time.UtcTime
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull

/**
 * 复习算法跨端一致性测试：直接执行仓库根目录 review_algorithm_test_cases.json（spec v1.0）
 * 的全部 8 条用例，不做二次转写（与 pkg/reviewengine/reviewengine_test.go 同构）。
 */

@Serializable
private data class SpecFile(
    val spec_version: String,
    val cases: List<SpecCase>,
)

@Serializable
private data class SpecCase(
    val id: String,
    val input: SpecInput? = null,
    val expected: SpecExpected? = null,
    val steps: List<SpecStep>? = null,
    val initial_state: SpecState? = null,
    val final_expected: SpecState? = null,
)

@Serializable
private data class SpecInput(val state: SpecState, val grade: String, val reviewed_at: String)

@Serializable
private data class SpecExpected(val state: SpecState, val next_review_at: String)

@Serializable
private data class SpecStep(
    val grade: String,
    val expected_interval: Double,
    val expected_mastery: String,
    val expected_consecutive: Int,
)

@Serializable
private data class SpecState(
    val interval_days: Double,
    val ease_factor: Double,
    val review_count: Int,
    val lapse_count: Int,
    val consecutive_remembered: Int,
    val mastery: String,
) {
    fun toState() = ReviewState(
        intervalDays = interval_days,
        easeFactor = ease_factor,
        reviewCount = review_count,
        lapseCount = lapse_count,
        consecutiveRemembered = consecutive_remembered,
        mastery = Mastery.valueOf(mastery),
    )
}

class ReviewEngineSpecTest {

    private val spec = Json { ignoreUnknownKeys = true }.decodeFromString<SpecFile>(loadSpecJson())

    @Test
    fun specMeta() {
        assertEquals("1.0", spec.spec_version)
        assertEquals(8, spec.cases.size, "spec v1.0 应包含全部 8 条用例")
    }

    @Test
    fun initialStateMatchesSpecConstants() {
        val s = ReviewEngine.initial()
        assertEquals(1.0, s.intervalDays)
        assertEquals(2.5, s.easeFactor)
        assertEquals(Mastery.UNMASTERED, s.mastery)
        // 首次录入：next_review_at = created_at + 1 day
        val created = UtcTime.parseIsoToEpochSec("2026-10-09T08:00:00Z")
        assertEquals("2026-10-10T08:00:00Z", UtcTime.formatEpochSec(ReviewEngine.nextReviewAt(s, created)))
    }

    @Test
    fun allSpecCases() {
        for (c in spec.cases) {
            if (c.steps != null) runSequenceCase(c) else runSingleCase(c)
        }
    }

    private fun runSingleCase(c: SpecCase) {
        val input = assertNotNull(c.input, "${c.id}: 缺少 input")
        val expected = assertNotNull(c.expected, "${c.id}: 缺少 expected")

        val s = ReviewEngine.schedule(input.state.toState(), Grade.valueOf(input.grade))
        assertState(c.id, s, expected.state)

        val reviewedAt = UtcTime.parseIsoToEpochSec(input.reviewed_at)
        val gotAt = ReviewEngine.nextReviewAt(s, reviewedAt)
        assertEquals(
            expected.next_review_at,
            UtcTime.formatEpochSec(gotAt),
            "${c.id}: next_review_at 不一致",
        )
    }

    private fun runSequenceCase(c: SpecCase) {
        var s = assertNotNull(c.initial_state, "${c.id}: 缺少 initial_state").toState()
        c.steps!!.forEachIndexed { i, step ->
            s = ReviewEngine.schedule(s, Grade.valueOf(step.grade))
            assertEquals(step.expected_interval, s.intervalDays, "${c.id} step ${i + 1}: interval")
            assertEquals(step.expected_mastery, s.mastery.name, "${c.id} step ${i + 1}: mastery")
            assertEquals(step.expected_consecutive, s.consecutiveRemembered, "${c.id} step ${i + 1}: consecutive")
        }
        assertState("${c.id}-final", s, assertNotNull(c.final_expected))
    }

    private fun assertState(id: String, got: ReviewState, want: SpecState) {
        assertEquals(want.interval_days, got.intervalDays, "$id: interval_days")
        assertEquals(want.ease_factor, got.easeFactor, "$id: ease_factor")
        assertEquals(want.review_count, got.reviewCount, "$id: review_count")
        assertEquals(want.lapse_count, got.lapseCount, "$id: lapse_count")
        assertEquals(want.consecutive_remembered, got.consecutiveRemembered, "$id: consecutive_remembered")
        assertEquals(want.mastery, got.mastery.name, "$id: mastery")
    }
}
