package com.exercitare.shared.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

internal val exercitareMobileScreens = listOf(
    Screen.Home,
    Screen.TodayReview,
    Screen.Mistakes,
    Screen.Capture,
    Screen.Tutor,
    Screen.More,
)

internal val exercitareWideScreens = listOf(
    Screen.Home,
    Screen.TodayReview,
    Screen.Mistakes,
    Screen.Capture,
    Screen.Tutor,
    Screen.Practice,
    Screen.Knowledge,
    Screen.Library,
    Screen.LearningPlan,
    Screen.Stats,
    Screen.Competition,
    Screen.Community,
    Screen.Settings,
    Screen.ModelPrivacy,
)

@Composable
fun ExercitareShell(
    current: Screen,
    wide: Boolean,
    onNavigate: (Screen) -> Unit,
    content: @Composable () -> Unit,
) {
    Row(Modifier.fillMaxSize().background(ExercitareColors.Background)) {
        if (wide) {
            Column(
                Modifier.width(232.dp).fillMaxHeight()
                    .verticalScroll(rememberScrollState())
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text(
                    "Exercitare",
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 16.dp),
                    color = ExercitareColors.Primary,
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                )
                exercitareWideScreens.forEach { destination ->
                    ExercitareSidebarItem(destination, current == destination) {
                        onNavigate(destination)
                    }
                }
            }
        }
        Column(Modifier.weight(1f).fillMaxHeight()) {
            Column(Modifier.weight(1f).fillMaxWidth()) { content() }
            if (!wide) {
                NavigationBar(containerColor = ExercitareColors.Surface) {
                    exercitareMobileScreens.forEach { destination ->
                        val selected = if (destination == Screen.More) {
                            current == Screen.More || current !in exercitareMobileScreens
                        } else {
                            current == destination
                        }
                        NavigationBarItem(
                            selected = selected,
                            onClick = { onNavigate(destination) },
                            icon = { Text(exercitareShortLabel(destination)) },
                            label = { Text(destination.label) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ExercitareSidebarItem(destination: Screen, selected: Boolean, onClick: () -> Unit) {
    val shape = RoundedCornerShape(12.dp)
    Text(
        destination.label,
        modifier = Modifier.fillMaxWidth().clip(shape)
            .background(if (selected) ExercitareColors.PrimarySoft else ExercitareColors.Background)
            .clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 11.dp),
        color = if (selected) ExercitareColors.Primary else ExercitareColors.SecondaryText,
        style = MaterialTheme.typography.bodyMedium,
        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
    )
}

@Composable
fun ExercitareMorePage(onNavigate: (Screen) -> Unit) {
    val destinations = exercitareWideScreens.filter { it !in exercitareMobileScreens } + Screen.Export
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("更多功能", style = MaterialTheme.typography.headlineSmall)
        destinations.forEach { destination ->
            ExercitareCard {
                OutlinedButton(
                    onClick = { onNavigate(destination) },
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
                ) { Text(destination.label) }
            }
        }
    }
}

@Composable
fun ExercitareCommunityPage(onNavigate: (Screen) -> Unit) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("班级与家庭", style = MaterialTheme.typography.headlineSmall)
        Text("班级作业与家庭授权分别使用现有在线权限和确认流程。", color = ExercitareColors.SecondaryText)
        ExercitareCard {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("班级与作业", style = MaterialTheme.typography.titleMedium)
                Text("查看班级、作业、整卷提交和教师反馈。")
                Button(onClick = { onNavigate(Screen.Classes) }) { Text("进入班级") }
            }
        }
        ExercitareCard {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("家庭与家长", style = MaterialTheme.typography.titleMedium)
                Text("管理本人主动授权、家庭协助和托管学习档案。")
                Button(onClick = { onNavigate(Screen.Family) }) { Text("进入家庭与家长") }
            }
        }
    }
}

@Composable
fun ExercitareModelPrivacyPage() {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("模型与隐私", style = MaterialTheme.typography.headlineSmall)
        ExercitareCard {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("AI 导师", style = MaterialTheme.typography.titleMedium)
                Text("默认不向模型发送错题、教材或笔记。每次提问前都要选择授权来源、预览完整外发内容并明确确认。")
                Text("AI 回答可能不准确；引用、不确定性和答案揭示以页面实际内容为准，不作为教师认证或掌握度证明。")
            }
        }
        ExercitareCard {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("本机与同步", style = MaterialTheme.typography.titleMedium)
                Text("错题、复习和离线变更先保存到本机 SQLite；联网后按现有同步协议上传。退出登录会清理本机账号数据与凭证。")
                Text("图片识别、在线练习、导出和家庭授权需要联网。语音只朗读明确选择的可见文本，不使用麦克风。")
            }
        }
    }
}

internal fun exercitareShortLabel(destination: Screen): String = when (destination) {
    Screen.Home -> "首"
    Screen.TodayReview -> "复"
    Screen.Mistakes -> "错"
    Screen.Capture -> "录"
    Screen.Tutor -> "AI"
    else -> "更"
}
