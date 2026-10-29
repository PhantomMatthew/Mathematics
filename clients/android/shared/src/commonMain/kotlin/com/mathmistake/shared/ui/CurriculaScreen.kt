package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

/** 设置 → 教材版本：按学科列出可选版本，当前选择在线保存；不选 = 不筛选（不默认任何版本）。 */
@Composable
fun CurriculaScreen(state: AppState) {
    val curricula by state.curricula.collectAsState()
    val selections by state.curriculumSelections.collectAsState()
    val subjects by state.subjects.collectAsState()
    val busy by state.busy.collectAsState()

    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("教材版本", style = MaterialTheme.typography.titleLarge)
        Text("选择后，知识图谱与各知识点选择器只显示该版本；不选择则显示全部。", style = MaterialTheme.typography.bodySmall)
        TextButton(onClick = { state.refreshCurricula() }, enabled = !busy) { Text("刷新") }
        val bySubject = curricula.groupBy { it.subjectId }
        if (bySubject.isEmpty() && !busy) Text("暂无可选教材版本")
        val subjectNames = subjects.associate { it.id to it.name }
        for ((subjectId, list) in bySubject.toSortedMap()) {
            val selected = selections[subjectId]
            Text(subjectNames[subjectId] ?: "学科 $subjectId", style = MaterialTheme.typography.titleMedium)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                RadioButton(selected = selected == null, onClick = { if (selected != null) state.selectCurriculum(subjectId, 0) }, enabled = !busy)
                Text("全部（不筛选）")
            }
            for (c in list.sortedBy { it.sortOrder }) {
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
                        if (c.stage.isNotBlank()) append(" · ${c.stage}")
                        if (c.deprecated) append("（已弃用）")
                    })
                }
            }
            HorizontalDivider()
        }
    }
}
