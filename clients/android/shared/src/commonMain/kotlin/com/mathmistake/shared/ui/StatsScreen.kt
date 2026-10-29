package com.mathmistake.shared.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.model.StatsOverview
import com.mathmistake.shared.model.StatsRange
import com.mathmistake.shared.model.TrendPoint
import com.mathmistake.shared.model.WeaknessItem

data class NormalizedTrend(
    val newMistakes: List<Float>,
    val reviewed: List<Float>,
    val mastered: List<Float>,
    val maximum: Int,
)

fun normalizeTrend(points: List<TrendPoint>): NormalizedTrend {
    val maximum = points.flatMap { listOf(it.newMistakes, it.reviewed, it.mastered) }.maxOrNull()?.coerceAtLeast(1) ?: 1
    return NormalizedTrend(
        newMistakes = points.map { it.newMistakes.toFloat() / maximum },
        reviewed = points.map { it.reviewed.toFloat() / maximum },
        mastered = points.map { it.mastered.toFloat() / maximum },
        maximum = maximum,
    )
}

@Composable
fun StatsScreen(state: AppState) {
    val snapshot by state.stats.collectAsState()
    val subjects by state.subjects.collectAsState()
    var subjectId by remember { mutableStateOf<Int?>(null) }
    var range by remember { mutableStateOf(StatsRange.WEEK) }
    var detailPointId by remember { mutableStateOf<Long?>(null) }

    LaunchedEffect(Unit) { state.refreshSubjects() }
    LaunchedEffect(subjectId, range) { state.refreshStats(subjectId, range) }

    LazyColumn(Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Text("学习统计", style = MaterialTheme.typography.headlineSmall)
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                FilterButton("全部学科", subjectId == null) { subjectId = null }
                for (subject in subjects) {
                    FilterButton(subject.name, subjectId == subject.id) { subjectId = subject.id }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                FilterButton("近 7 天", range == StatsRange.WEEK) { range = StatsRange.WEEK }
                FilterButton("近 30 天", range == StatsRange.MONTH) { range = StatsRange.MONTH }
                FilterButton("近 90 天", range == StatsRange.QUARTER) { range = StatsRange.QUARTER }
            }
            Text(
                "学科筛选仅影响薄弱知识点与趋势，总览为全部学科数据",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        snapshot?.let { data ->
            item { StatsOverviewGrid(data.overview) }
            item { WeaknessCard(data.weakness, onOpen = { detailPointId = it }) }
            item { TrendCard(data.trend) }
        } ?: item {
            Text("统计数据尚未加载", style = MaterialTheme.typography.bodyMedium)
            Button(onClick = { state.refreshStats(subjectId, range) }) { Text("重试") }
        }
    }
    detailPointId?.let { id ->
        KnowledgeDetailDialog(state = state, initialPointId = id, onDismiss = { detailPointId = null })
    }
}

@Composable
private fun FilterButton(label: String, selected: Boolean, onClick: () -> Unit) {
    if (selected) {
        Button(onClick = {}) { Text(label) }
    } else {
        OutlinedButton(onClick = onClick) { Text(label) }
    }
}

@Composable
private fun StatsOverviewGrid(overview: StatsOverview) {
    val metrics = listOf(
        Triple("总错题", overview.totalMistakes.toString(), "题"),
        Triple("已掌握", overview.masteredCount.toString(), "题"),
        Triple("掌握率", "${(overview.masteryRate * 100).formatOneDecimal()}%", ""),
        Triple("连续复习", overview.streakDays.toString(), "天"),
        Triple("本周新增", overview.weekNewCount.toString(), "题"),
        Triple("本周复习", overview.weekReviewCount.toString(), "次"),
    )
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        for (row in metrics.chunked(2)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for ((title, value, unit) in row) {
                    Card(Modifier.weight(1f)) {
                        Column(Modifier.padding(16.dp)) {
                            Text(title, style = MaterialTheme.typography.bodySmall)
                            Text("$value $unit", style = MaterialTheme.typography.headlineSmall)
                        }
                    }
                }
            }
        }
    }
}

private fun Double.formatOneDecimal(): String {
    val rounded = kotlin.math.round(this * 10) / 10.0
    return if (rounded == rounded.toInt().toDouble()) "${rounded.toInt()}.0" else rounded.toString()
}

@Composable
private fun WeaknessCard(items: List<WeaknessItem>, onOpen: (Long) -> Unit) {
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("薄弱知识点", style = MaterialTheme.typography.titleMedium)
            if (items.isEmpty()) {
                Text("当前筛选下暂无薄弱知识点", style = MaterialTheme.typography.bodyMedium)
            } else {
                val maximum = items.maxOf { it.weaknessScore }.coerceAtLeast(0.001)
                for (item in items) {
                    Column(Modifier.fillMaxWidth().clickable { onOpen(item.kp.id) }) {
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                            Text(item.kp.name, style = MaterialTheme.typography.bodyMedium)
                            Text(
                                "${item.mistakeCount} 题 · 未掌握 ${item.unmasteredCount}",
                                style = MaterialTheme.typography.bodySmall,
                            )
                        }
                        Canvas(Modifier.fillMaxWidth().height(7.dp)) {
                            drawRoundRect(color = Color.Gray.copy(alpha = 0.2f))
                            drawRoundRect(
                                color = Color(0xFFF59E0B),
                                size = size.copy(width = size.width * (item.weaknessScore / maximum).toFloat().coerceIn(0f, 1f)),
                            )
                        }
                        Text(
                            "薄弱度 ${item.weaknessScore.formatOneDecimal()} · 遗忘 ${item.totalLapses} 次",
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun TrendCard(points: List<TrendPoint>) {
    Card(Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp)) {
            Text("学习趋势", style = MaterialTheme.typography.titleMedium)
            if (points.isEmpty()) {
                Text("当前筛选下暂无趋势数据", style = MaterialTheme.typography.bodyMedium)
                return@Column
            }
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                TrendLegend("新增", MaterialTheme.colorScheme.primary)
                TrendLegend("复习", Color(0xFF16A34A))
                TrendLegend("掌握", Color(0xFFF59E0B))
            }
            Spacer(Modifier.height(8.dp))
            TrendChart(points, Modifier.fillMaxWidth().height(240.dp))
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(shortDate(points.first().date), style = MaterialTheme.typography.bodySmall)
                Text(shortDate(points.last().date), style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}

@Composable
private fun TrendLegend(label: String, color: Color) {
    Row {
        Canvas(Modifier.width(10.dp).height(10.dp)) { drawCircle(color) }
        Spacer(Modifier.width(4.dp))
        Text(label, style = MaterialTheme.typography.bodySmall)
    }
}

@Composable
private fun TrendChart(points: List<TrendPoint>, modifier: Modifier) {
    val normalized = remember(points) { normalizeTrend(points) }
    val lineColor = MaterialTheme.colorScheme.primary
    val reviewColor = Color(0xFF16A34A)
    val masteredColor = Color(0xFFF59E0B)
    val gridColor = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.15f)
    Canvas(modifier.semantics { contentDescription = "新增错题、复习次数与掌握数量的趋势折线图，峰值 ${normalized.maximum}" }) {
        val horizontalPadding = 8.dp.toPx()
        val verticalPadding = 8.dp.toPx()
        val plotWidth = (size.width - horizontalPadding * 2).coerceAtLeast(1f)
        val plotHeight = (size.height - verticalPadding * 2).coerceAtLeast(1f)
        repeat(5) { step ->
            val y = verticalPadding + plotHeight * step / 4
            drawLine(gridColor, Offset(horizontalPadding, y), Offset(horizontalPadding + plotWidth, y))
        }

        fun drawSeries(values: List<Float>, color: Color) {
            val path = Path()
            values.forEachIndexed { index, value ->
                val x = if (values.size == 1) horizontalPadding + plotWidth / 2 else horizontalPadding + plotWidth * index / (values.size - 1)
                val y = verticalPadding + plotHeight * (1 - value)
                if (index == 0) path.moveTo(x, y) else path.lineTo(x, y)
                drawCircle(color, radius = 2.dp.toPx(), center = Offset(x, y))
            }
            drawPath(path, color, style = Stroke(width = 2.dp.toPx(), cap = StrokeCap.Round))
        }
        drawSeries(normalized.newMistakes, lineColor)
        drawSeries(normalized.reviewed, reviewColor)
        drawSeries(normalized.mastered, masteredColor)
    }
}

private fun shortDate(date: String): String {
    val parts = date.split('-')
    return if (parts.size == 3) "${parts[1].toIntOrNull() ?: 0}/${parts[2].toIntOrNull() ?: 0}" else date
}
