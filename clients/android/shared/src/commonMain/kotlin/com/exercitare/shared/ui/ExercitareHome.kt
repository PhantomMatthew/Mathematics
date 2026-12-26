package com.exercitare.shared.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.exercitare.shared.model.Mistake
import com.exercitare.shared.model.StatsSnapshot
import kotlin.math.roundToInt

@Composable
fun ExercitareHomePage(state: AppState, wide: Boolean) {
    val today by state.today.collectAsState()
    val mistakes by state.mistakes.collectAsState()
    val stats by state.stats.collectAsState()
    val profile by state.profile.collectAsState()
    val token by state.token.collectAsState()
    var question by remember { mutableStateOf("") }
    LaunchedEffect(state) { state.refreshHome() }

    val active = mistakes.filterNot { it.isArchived }
    val due = today?.items.orEmpty().size
    val mastery = exercitareMasteryPercent(active, stats)
    val mastered = active.count { it.mastery == "MASTERED" }
    val name = profile?.nickname?.ifBlank { null }
        ?: token?.user?.nickname?.ifBlank { null } ?: "同学"
    val weakness = stats?.weakness.orEmpty()
    val overview = stats?.overview

    LazyColumn(
        Modifier.fillMaxSize().padding(horizontal = if (wide) 24.dp else 16.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text("你好，$name", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                Text(
                    if (due > 0) "今天有 $due 道错题待复习" else "今日复习已完成",
                    color = ExercitareColors.SecondaryText,
                    style = MaterialTheme.typography.titleMedium,
                )
            }
        }
        item {
            if (wide) {
                Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    Box(Modifier.weight(1f)) {
                        ExercitareMasteryCard(mastery, active.size, mastered)
                    }
                    Box(Modifier.weight(1f)) {
                        ExercitareWeekCard(
                            reviews = overview?.weekReviewCount,
                            newMistakes = overview?.weekNewCount,
                            streak = overview?.streakDays,
                        )
                    }
                }
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    ExercitareMasteryCard(mastery, active.size, mastered)
                    ExercitareWeekCard(
                        reviews = overview?.weekReviewCount,
                        newMistakes = overview?.weekNewCount,
                        streak = overview?.streakDays,
                    )
                }
            }
        }
        item {
            if (wide) {
                Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                    Column(Modifier.weight(1.7f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        ExercitareContinueLearning(state, due, active.size, weakness.firstOrNull()?.kp?.name)
                        ExercitareAskCard(
                            question = question,
                            onQuestionChange = { question = it },
                            onAsk = { state.openTutor(question) },
                        )
                    }
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        ExercitareProfileCard(name, mastery, weakness.map { it.kp.name })
                        ExercitareTodayCard(state, due, weakness.size)
                    }
                }
            } else {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    ExercitareContinueLearning(state, due, active.size, weakness.firstOrNull()?.kp?.name)
                    ExercitareAskCard(
                        question = question,
                        onQuestionChange = { question = it },
                        onAsk = { state.openTutor(question) },
                    )
                    ExercitareProfileCard(name, mastery, weakness.map { it.kp.name })
                    ExercitareTodayCard(state, due, weakness.size)
                }
            }
        }
    }
}

@Composable
private fun ExercitareMasteryCard(mastery: Int, total: Int, mastered: Int) {
    ExercitareCard {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("掌握率", color = ExercitareColors.SecondaryText)
            Text("$mastery%", style = MaterialTheme.typography.displaySmall, color = ExercitareColors.Primary)
            LinearProgressIndicator(
                progress = { mastery / 100f },
                modifier = Modifier.fillMaxWidth().height(8.dp),
                color = ExercitareColors.Primary,
                trackColor = ExercitareColors.PrimarySoft,
            )
            Text("共 $total 道错题 · 已掌握 $mastered 道", color = ExercitareColors.SecondaryText)
        }
    }
}

@Composable
private fun ExercitareWeekCard(reviews: Int?, newMistakes: Int?, streak: Int?) {
    ExercitareCard {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("本周学习", color = ExercitareColors.SecondaryText)
            Text("${reviews?.toString() ?: "--"} 次", style = MaterialTheme.typography.displaySmall)
            Text("本周新增 ${newMistakes?.toString() ?: "--"} 道错题")
            Text("连续复习 ${streak?.toString() ?: "--"} 天", color = ExercitareColors.SecondaryText)
        }
    }
}

@Composable
private fun ExercitareContinueLearning(state: AppState, due: Int, total: Int, weakest: String?) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text("继续学习", modifier = Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
            OutlinedButton(onClick = { state.navigate(Screen.LearningPlan) }) { Text("查看计划") }
        }
        ExercitareActionRow(
            title = if (due > 0) "今日复习 · $due 道" else "今日复习",
            subtitle = if (due > 0) "先回忆，再看答案" else "今天的队列已清空",
            onClick = { state.navigate(Screen.TodayReview) },
        )
        ExercitareActionRow(
            title = "错题巩固 · $total 道",
            subtitle = "按掌握度筛选并重新作答",
            highlighted = true,
            onClick = { state.navigate(Screen.Mistakes) },
        )
        ExercitareActionRow(
            title = "智能练习 · 专项练习",
            subtitle = weakest?.let { "优先巩固：$it" } ?: "根据真实练习与错题选择练习内容",
            onClick = { state.navigate(Screen.Practice) },
        )
    }
}

@Composable
private fun ExercitareActionRow(title: String, subtitle: String, highlighted: Boolean = false, onClick: () -> Unit) {
    Surface(
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick),
        shape = RoundedCornerShape(16.dp),
        color = if (highlighted) ExercitareColors.PrimarySoft else ExercitareColors.Surface,
    ) {
        Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(title, fontWeight = FontWeight.SemiBold)
                Text(subtitle, color = ExercitareColors.SecondaryText, style = MaterialTheme.typography.bodySmall)
            }
            Text("›", color = ExercitareColors.Primary, style = MaterialTheme.typography.titleLarge)
        }
    }
}

@Composable
private fun ExercitareAskCard(question: String, onQuestionChange: (String) -> Unit, onAsk: () -> Unit) {
    Surface(shape = RoundedCornerShape(22.dp), color = ExercitareColors.Primary) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("AI 导师", color = ExercitareColors.PrimarySoft, style = MaterialTheme.typography.labelLarge)
            Text("卡在哪一步？问问导师", color = ExercitareColors.Surface, style = MaterialTheme.typography.titleLarge)
            Text("选择来源并确认外发内容后，依据你的材料回答", color = ExercitareColors.PrimarySoft)
            OutlinedTextField(
                value = question,
                onValueChange = onQuestionChange,
                modifier = Modifier.fillMaxWidth(),
                placeholder = { Text("例如：为什么顶点在右边？") },
                singleLine = true,
            )
            Button(onClick = onAsk, enabled = question.isNotBlank()) { Text("预览提问") }
        }
    }
}

@Composable
private fun ExercitareProfileCard(name: String, mastery: Int, weakness: List<String>) {
    ExercitareCard {
        Column(Modifier.padding(18.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            Surface(Modifier.size(64.dp), shape = CircleShape, color = ExercitareColors.Primary) {
                Box(contentAlignment = Alignment.Center) {
                    Text(name.take(1), color = ExercitareColors.Surface, style = MaterialTheme.typography.headlineMedium)
                }
            }
            Text(name, modifier = Modifier.padding(top = 10.dp), style = MaterialTheme.typography.titleLarge)
            Text("个人学习档案", color = ExercitareColors.SecondaryText)
            Text("当前掌握率 $mastery%", modifier = Modifier.padding(top = 12.dp), color = ExercitareColors.Primary)
            if (weakness.isNotEmpty()) {
                Text("待巩固：${weakness.take(3).joinToString("、")}", color = ExercitareColors.SecondaryText)
            }
        }
    }
}

@Composable
private fun ExercitareTodayCard(state: AppState, due: Int, weakness: Int) {
    ExercitareCard {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("今日安排", style = MaterialTheme.typography.titleMedium)
            ExercitareActionRow(
                title = "今日复习",
                subtitle = if (due > 0) "$due 道待完成" else "队列已清空",
                onClick = { state.navigate(Screen.TodayReview) },
            )
            ExercitareActionRow(
                title = "薄弱知识点",
                subtitle = "$weakness 个待巩固",
                onClick = { state.navigate(Screen.Knowledge) },
            )
        }
    }
}

internal fun exercitareMasteryPercent(mistakes: List<Mistake>, stats: StatsSnapshot?): Int {
    stats?.let { return (it.overview.masteryRate * 100).roundToInt().coerceIn(0, 100) }
    if (mistakes.isEmpty()) return 0
    val mastered = mistakes.count { it.mastery == "MASTERED" }
    return (mastered * 100.0 / mistakes.size).roundToInt().coerceIn(0, 100)
}
