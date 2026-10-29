package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.knowledge.CurriculumStage

/** 设置 → 教材版本：按学科列出可选版本，当前选择在线保存；不选 = 不筛选（不默认任何版本）。 */
@Composable
fun CurriculaScreen(state: AppState) {
    val curricula by state.curricula.collectAsState()
    val selections by state.curriculumSelections.collectAsState()
    val subjects by state.subjects.collectAsState()
    val busy by state.busy.collectAsState()
    val profile by state.profile.collectAsState()
    var stageChoice by remember { mutableStateOf<CurriculumStage?>(null) }
    val stage = stageChoice ?: CurriculumStage.forGrade(profile?.grade)
    var gradeFilter by remember { mutableStateOf(0) }
    var gradeMenu by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("教材版本", style = MaterialTheme.typography.titleLarge)
        Text("学段与年级仅筛选目录，不改变已选版本或已有错题关联；选择“全年级”可跨年级浏览。草案概念节点可试用，未审核的关系边不用于权威诊断，框架不代表已发布教材。体育、艺术、劳动、技术等实践类学科的文字练习仅用于知识理解与反思，不自动评定体能、艺术表现或操作技能。", style = MaterialTheme.typography.bodySmall)
        Row {
            for (option in CurriculumStage.entries) {
                TextButton(onClick = { stageChoice = option }) {
                    Text(if (stage == option) "✓ ${option.label}" else option.label)
                }
                Box {
                    TextButton(onClick = { gradeMenu = true }) {
                        Text(if (gradeFilter == 0) "全年级" else "$gradeFilter 年级")
                    }
                    DropdownMenu(expanded = gradeMenu, onDismissRequest = { gradeMenu = false }) {
                        for (grade in 0..12) {
                            val label = if (grade == 0) "全年级"
                                else "$grade 年级${if (grade == profile?.grade) "（我的年级）" else ""}"
                            DropdownMenuItem(
                                text = { Text(label) },
                                onClick = { gradeFilter = grade; gradeMenu = false },
                            )
                        }
                    }
                }
            }
        }
        TextButton(onClick = { state.refreshCurricula() }, enabled = !busy) { Text("刷新") }
        val bySubject = curricula.groupBy { it.subjectId }
        if (bySubject.isEmpty() && !busy) Text("暂无可选教材版本")
        val subjectNames = subjects.associate { it.id to it.name }
        for (subjectId in (bySubject.keys + selections.keys).sorted()) {
            val list = bySubject[subjectId].orEmpty()
            val selected = selections[subjectId]
            val options = stage.options(list, selected, gradeFilter)
            Text(subjectNames[subjectId] ?: "学科 $subjectId", style = MaterialTheme.typography.titleMedium)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                RadioButton(selected = selected == null || selected == 0, onClick = { if (selected != null) state.selectCurriculum(subjectId, 0) }, enabled = !busy)
                Text("全部（不筛选）")
            }
            if (options.isEmpty()) Text("当前筛选暂无版本，可切换学段或选择全年级")
            if (selected != null && selected > 0 && options.none { it.id == selected }) {
                Text("已选版本不在当前目录，选择仍保留；可切换版本或选择全部。")
            }
            for (c in options) {
                // 已弃用版本仍可显示，但仅当前已选中时才保持选中，不可新选
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    RadioButton(
                        selected = selected == c.id,
                        onClick = { if (selected != c.id) state.selectCurriculum(subjectId, c.id) },
                        enabled = !busy && (!c.deprecated || selected == c.id),
                    )
                    Text(buildString {
                        append(c.name)
                        if (c.publisher.isNotBlank()) append(" · ${c.publisher}")
                        append(" · ${CurriculumStage.stageLabel(c.stage)}")
                        append(" · ${c.metadataLabel}")
                        if (!stage.matches(c)) append(" · 已选 · 不在当前学段")
                        if (!c.includesGrade(gradeFilter)) append(" · 已选 · 不在当前年级")
                        if (c.deprecated) append("（已弃用）")
                    })
                }
            }
            HorizontalDivider()
        }
    }
}
