package com.mathmistake.shared.review

import kotlin.math.floor
import kotlin.math.min
import kotlin.math.round

/**
 * 复习算法（SM-2 简化版）Kotlin 实现。
 * 唯一权威规格：仓库根目录 review_algorithm_test_cases.json（spec v1.0），
 * 与 Go 参考实现 pkg/reviewengine/reviewengine.go 行为完全一致，
 * 共同通过同一组 8 条用例（见 commonTest ReviewEngineSpecTest）。
 * 对应文档：ARCHITECTURE.md §8。
 */
object ReviewEngine {
    const val INITIAL_INTERVAL_DAYS = 1.0
    const val INITIAL_EASE_FACTOR = 2.5
    const val FUZZY_FACTOR = 1.2
    const val FUZZY_CAP_DAYS = 7.0
    const val FORGOT_INTERVAL_DAYS = 1.0

    /** 连续 REMEMBERED 达到此次数后 mastery 升为 MASTERED */
    const val MASTERED_THRESHOLD = 3
    const val SECONDS_PER_DAY = 86_400L

    /** 首次录入时的初始状态（spec：next_review_at = created_at + 1 day） */
    fun initial(): ReviewState = ReviewState()

    /**
     * HALF_UP 保留 1 位小数（6.25 → 6.3），跨端一致的舍入规则。
     * 注意：kotlin.math.round 在 JVM 上是 Math.rint（HALF_EVEN，62.5 → 62），
     * 与 Go math.Round（平局远离 0）不一致；间隔恒为正数，floor(x + 0.5) 即 HALF_UP。
     */
    fun roundTenth(x: Double): Double = floor(x * 10 + 0.5) / 10

    /** 根据自评结果计算下一状态（纯函数，无副作用）。 */
    fun schedule(s: ReviewState, g: Grade): ReviewState = when (g) {
        Grade.REMEMBERED -> {
            val consecutive = s.consecutiveRemembered + 1
            s.copy(
                intervalDays = roundTenth(s.intervalDays * s.easeFactor),
                reviewCount = s.reviewCount + 1,
                consecutiveRemembered = consecutive,
                mastery = if (consecutive >= MASTERED_THRESHOLD) Mastery.MASTERED else Mastery.REVIEWING,
            )
        }
        Grade.FUZZY -> s.copy(
            intervalDays = min(roundTenth(s.intervalDays * FUZZY_FACTOR), FUZZY_CAP_DAYS),
            reviewCount = s.reviewCount + 1,
            consecutiveRemembered = 0,
            // FUZZY 不改变 mastery
        )
        Grade.FORGOT -> s.copy(
            intervalDays = FORGOT_INTERVAL_DAYS,
            reviewCount = s.reviewCount + 1,
            lapseCount = s.lapseCount + 1,
            consecutiveRemembered = 0,
            mastery = demote(s.mastery),
        )
    }

    /** FORGOT 阶梯式回退：MASTERED→REVIEWING→UNMASTERED。 */
    private fun demote(m: Mastery): Mastery = when (m) {
        Mastery.MASTERED -> Mastery.REVIEWING
        else -> Mastery.UNMASTERED
    }

    /**
     * next_review_at = reviewed_at + interval_days（1 天 = 86400s，0.1 天 = 8640s）。
     * intervalDays 只取 0.1 精度的值，乘积距最近整数远小于 0.5s，
     * 四舍五入到整秒消除二进制浮点尾差（与 Go time.Duration 截断在双精度舍入后等价）。
     */
    fun nextReviewAt(s: ReviewState, reviewedAtEpochSec: Long): Long =
        reviewedAtEpochSec + round(s.intervalDays * SECONDS_PER_DAY).toLong()
}

enum class Grade { FORGOT, FUZZY, REMEMBERED }

enum class Mastery { UNMASTERED, REVIEWING, MASTERED }

/** 与 review_plans 表字段一一对应。 */
data class ReviewState(
    val intervalDays: Double = ReviewEngine.INITIAL_INTERVAL_DAYS,
    val easeFactor: Double = ReviewEngine.INITIAL_EASE_FACTOR,
    val reviewCount: Int = 0,
    val lapseCount: Int = 0,
    val consecutiveRemembered: Int = 0,
    val mastery: Mastery = Mastery.UNMASTERED,
)
