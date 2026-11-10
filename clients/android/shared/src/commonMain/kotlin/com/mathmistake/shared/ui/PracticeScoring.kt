package com.mathmistake.shared.ui

import com.mathmistake.shared.model.PracticeResultItem
import com.mathmistake.shared.model.PracticeSetResult
import com.mathmistake.shared.model.RubricPoint

/** 与服务端一致：score_ratio ≥ 0.999 才算全对。 */
const val FULL_CREDIT_RATIO = 0.999

enum class ResultVerdict { CORRECT, PARTIAL, WRONG, PENDING }

/** 判定：有 score_ratio 以其为准；缺失（旧服务端/旧数据）回退 is_correct。 */
fun resultVerdict(item: PracticeResultItem): ResultVerdict {
    val ratio = item.effectiveScoreRatio
    if (ratio != null) {
        return when {
            ratio >= FULL_CREDIT_RATIO -> ResultVerdict.CORRECT
            ratio > 0.0 -> ResultVerdict.PARTIAL
            else -> ResultVerdict.WRONG
        }
    }
    return when (item.isCorrect) {
        true -> ResultVerdict.CORRECT
        false -> ResultVerdict.WRONG
        null -> ResultVerdict.PENDING
    }
}

fun scoreRatioPercent(ratio: Double): Int = kotlin.math.round(ratio.coerceIn(0.0, 1.0) * 100).toInt()

/** 行内标签：部分正确带百分比。 */
fun verdictLabel(item: PracticeResultItem): String = when (resultVerdict(item)) {
    ResultVerdict.CORRECT -> "正确"
    ResultVerdict.PARTIAL -> "部分正确 ${scoreRatioPercent(item.effectiveScoreRatio ?: 0.0)}%"
    ResultVerdict.WRONG -> "错误"
    ResultVerdict.PENDING -> "判分中"
}

/** 无障碍朗读文案（不依赖颜色区分）。 */
fun verdictAccessibility(item: PracticeResultItem): String {
    val head = "第 ${item.seq} 题，"
    return head + when (resultVerdict(item)) {
        ResultVerdict.CORRECT -> "回答正确"
        ResultVerdict.PARTIAL -> {
            val awarded = item.rubric.count { it.awarded }
            "部分正确，得分率百分之${scoreRatioPercent(item.effectiveScoreRatio ?: 0.0)}" +
                if (item.rubric.isNotEmpty()) "，${item.rubric.size} 个得分点中得 $awarded 个" else ""
        }
        ResultVerdict.WRONG -> "回答错误"
        ResultVerdict.PENDING -> "判分中"
    }
}

/** 得分点一行：「✓ 点 — 理由」/「✗ 点 — 理由」。 */
fun rubricLine(p: RubricPoint): String =
    (if (p.awarded) "✓ " else "✗ ") + p.point + p.reason.takeIf { it.isNotBlank() }?.let { " — $it" }.orEmpty()

fun rubricAccessibility(p: RubricPoint): String =
    (if (p.awarded) "得分点已得分：" else "得分点未得分：") + p.point + p.reason.takeIf { it.isNotBlank() }?.let { "，$it" }.orEmpty()

/** 套卷头部：优先 earned/total（得分率），缺省回退旧 set.score；统计对/部分/错/判分中。 */
fun resultSummary(result: PracticeSetResult): String {
    val verdicts = result.items.map(::resultVerdict)
    val correct = verdicts.count { it == ResultVerdict.CORRECT }
    val partial = verdicts.count { it == ResultVerdict.PARTIAL }
    val wrong = verdicts.count { it == ResultVerdict.WRONG }
    val pending = verdicts.count { it == ResultVerdict.PENDING }
    val earned = result.earned
    val total = result.total
    val score = result.set.score?.let { formatScore(it) } ?: "—"
    val maximum = result.maxTotal ?: total?.toDouble()
    val points = if (earned != null && maximum != null) " · 得分 ${formatScore(earned)}/${formatScore(maximum)}" else ""
    return "得分 $score$points · $correct 对" +
        (if (partial > 0) " / $partial 部分正确" else "") +
        " / $wrong 错" + if (pending > 0) " · $pending 题判分中" else ""
}
