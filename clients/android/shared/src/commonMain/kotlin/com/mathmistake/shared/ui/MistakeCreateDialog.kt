package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.model.MistakeContent

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MistakeCreateDialog(state: AppState, onDismiss: () -> Unit) {
    val subjects by state.subjects.collectAsState()
    val forest by state.knowledgeForest.collectAsState()
    val tags by state.tags.collectAsState()
    var subjectId by remember { mutableStateOf<Int?>(null) }
    var stem by remember { mutableStateOf("") }
    var stemLatex by remember { mutableStateOf("") }
    var answer by remember { mutableStateOf("") }
    var myAnswer by remember { mutableStateOf("") }
    var analysis by remember { mutableStateOf("") }
    var difficulty by remember { mutableIntStateOf(3) }
    var selectedKpIds by remember { mutableStateOf(setOf<Long>()) }
    var selectedTagIds by remember { mutableStateOf(setOf<String>()) }
    var subjectMenu by remember { mutableStateOf(false) }
    var difficultyMenu by remember { mutableStateOf(false) }
    val points = forest.flatMap { flattenSubjectPoints(it.roots) }.filter { it.subjectId == subjectId }
    val valid = subjects.any { it.id == subjectId } && stem.isNotBlank() && answer.isNotBlank()

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("新建错题") },
        text = {
            Column(Modifier.width(560.dp).height(560.dp).verticalScroll(rememberScrollState())) {
                ExposedDropdownMenuBox(expanded = subjectMenu, onExpandedChange = { subjectMenu = it }) {
                    OutlinedTextField(
                        value = subjects.firstOrNull { it.id == subjectId }?.name ?: "请选择",
                        onValueChange = {},
                        readOnly = true,
                        label = { Text("学科") },
                        trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(subjectMenu) },
                        modifier = Modifier.menuAnchor(),
                    )
                    ExposedDropdownMenu(expanded = subjectMenu, onDismissRequest = { subjectMenu = false }) {
                        for (subject in subjects) {
                            DropdownMenuItem(
                                text = { Text(subject.name) },
                                onClick = {
                                    subjectId = subject.id
                                    selectedKpIds = emptySet()
                                    subjectMenu = false
                                },
                            )
                        }
                    }
                }
                if (subjects.isEmpty()) Text("暂无学科目录，请先同步知识目录", color = MaterialTheme.colorScheme.error)
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(value = stem, onValueChange = { stem = it }, label = { Text("题干") }, minLines = 3)
                OutlinedTextField(value = stemLatex, onValueChange = { stemLatex = it }, label = { Text("题干 LaTeX（可选）") })
                OutlinedTextField(value = answer, onValueChange = { answer = it }, label = { Text("正确答案") })
                OutlinedTextField(value = myAnswer, onValueChange = { myAnswer = it }, label = { Text("我的错误答案（可选）") })
                OutlinedTextField(value = analysis, onValueChange = { analysis = it }, label = { Text("解析（可选）") }, minLines = 2)
                Spacer(Modifier.height(8.dp))
                ExposedDropdownMenuBox(expanded = difficultyMenu, onExpandedChange = { difficultyMenu = it }) {
                    OutlinedTextField(
                        value = "$difficulty 级",
                        onValueChange = {},
                        readOnly = true,
                        label = { Text("难度") },
                        trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(difficultyMenu) },
                        modifier = Modifier.menuAnchor(),
                    )
                    ExposedDropdownMenu(expanded = difficultyMenu, onDismissRequest = { difficultyMenu = false }) {
                        for (value in 1..5) {
                            DropdownMenuItem(text = { Text("$value 级") }, onClick = { difficulty = value; difficultyMenu = false })
                        }
                    }
                }
                Spacer(Modifier.height(12.dp))
                Text("知识点", style = MaterialTheme.typography.titleSmall)
                for (point in points) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(
                            checked = point.id in selectedKpIds,
                            onCheckedChange = { checked ->
                                selectedKpIds = if (checked) selectedKpIds + point.id else selectedKpIds - point.id
                            },
                        )
                        Text(point.name)
                    }
                }
                if (subjectId != null && points.isEmpty()) Text("当前学科暂无知识点")
                Spacer(Modifier.height(12.dp))
                Text("标签", style = MaterialTheme.typography.titleSmall)
                for (tag in tags) {
                    FilterChip(
                        selected = tag.id in selectedTagIds,
                        onClick = { selectedTagIds = if (tag.id in selectedTagIds) selectedTagIds - tag.id else selectedTagIds + tag.id },
                        label = { Text(tag.name) },
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = valid,
                onClick = {
                    val id = subjectId ?: return@TextButton
                    state.createMistake(
                        subjectId = id,
                        content = MistakeContent(
                            stemText = stem.trim(),
                            stemLatex = stemLatex.trim(),
                            answer = answer.trim(),
                            myAnswer = myAnswer.trim(),
                            analysis = analysis.trim(),
                        ),
                        difficulty = difficulty,
                        kpIds = selectedKpIds.toList(),
                        tagIds = selectedTagIds.toList(),
                    )
                    onDismiss()
                },
            ) { Text("保存") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("取消") } },
    )
}

private fun flattenSubjectPoints(roots: List<com.mathmistake.shared.knowledge.KnowledgeNode>): List<com.mathmistake.shared.model.KnowledgePoint> =
    roots.flatMap { listOf(it.point) + flattenSubjectPoints(it.children) }
