package com.mathmistake.shared.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import com.mathmistake.shared.model.PracticeResultItem
import com.mathmistake.shared.model.PracticeSetResult
import com.mathmistake.shared.net.CompetitionClient
import kotlinx.coroutines.launch

@Composable
fun AssignmentAnswerReviewDialog(
    client: CompetitionClient,
    assignmentId: String,
    studentId: String,
    studentName: String,
    onDismiss: () -> Unit,
) {
    val coroutineScope = rememberCoroutineScope()
    var result by remember { mutableStateOf<PracticeSetResult?>(null) }
    var scores by remember { mutableStateOf<Map<String, String>>(emptyMap()) }
    var comments by remember { mutableStateOf<Map<String, String>>(emptyMap()) }
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    suspend fun load() {
        loading = true
        runCatching { client.answers(assignmentId, studentId) }.onSuccess { value ->
            result = value
            scores = value.items.associate { it.itemId to "${((it.effectiveScoreRatio ?: 0.0) * 100).toInt()}" }
            comments = value.items.associate { it.itemId to (it.review?.comment ?: "") }
            error = null
        }.onFailure { error = it.message }
        loading = false
    }
    LaunchedEffect(assignmentId, studentId) { load() }

    fun review(item: PracticeResultItem) {
        val percent = scores[item.itemId]?.toDoubleOrNull()
        if (percent == null || percent !in 0.0..100.0 || item.attemptId.isBlank()) {
            error = "得分率须在 0–100 之间"
            return
        }
        coroutineScope.launch {
            loading = true
            runCatching {
                client.reviewAnswer(
                    assignmentId, studentId, item.attemptId, percent / 100,
                    comments[item.itemId].orEmpty(), item.review?.version ?: 0,
                )
            }.onSuccess { load() }.onFailure { error = it.message; loading = false }
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("${studentName}的作答") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                if (loading) CircularProgressIndicator()
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                result?.let { value ->
                    Text("${value.set.title} · 总分 ${value.set.score ?: "待定"} / 满分 ${value.maxTotal ?: "待定"}")
                    Text("人工评分优先于自动得分", style = MaterialTheme.typography.bodySmall)
                    value.items.sortedBy { it.seq }.forEach { item ->
                        Text("第 ${item.seq} 题 ${item.partLabel} · 满分 ${item.maxScore}", style = MaterialTheme.typography.titleSmall)
                        Text(item.problem.content.partPromptText.ifBlank { item.problem.content.stemText })
                        Text("学生答案：${item.userAnswer.ifBlank { "（未作答）" }}")
                        if (item.problem.content.answer.isNotBlank()) Text("参考答案：${item.problem.content.answer}")
                        if (item.problem.content.analysis.isNotBlank()) Text("解析：${item.problem.content.analysis}")
                        if (item.provisional) Text("当前为暂定得分")
                        OutlinedTextField(
                            scores[item.itemId].orEmpty(),
                            { scores = scores + (item.itemId to it.filter { c -> c.isDigit() || c == '.' }) },
                            label = { Text("得分率（0–100）") },
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            comments[item.itemId].orEmpty(),
                            { comments = comments + (item.itemId to it.take(2000)) },
                            label = { Text("教师评语") },
                            modifier = Modifier.fillMaxWidth(),
                        )
                        Button(onClick = { review(item) }, enabled = !loading && item.attemptId.isNotBlank()) {
                            Text(if (item.review == null) "提交评分" else "更新评分")
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("关闭") } },
    )
}
