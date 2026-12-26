package com.exercitare.shared.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.exercitare.shared.model.Curriculum
import com.exercitare.shared.model.KnowledgeLineage
import com.exercitare.shared.model.KpMappingsResponse
import com.exercitare.shared.model.KnowledgePoint
import com.exercitare.shared.model.KnowledgePointDetail

@Composable
fun KnowledgeDetailDialog(state: AppState, initialPointId: Long, onDismiss: () -> Unit) {
    var pointId by remember { mutableLongStateOf(initialPointId) }
    var selectedTab by remember { mutableIntStateOf(0) }
    val detail by state.knowledgePoint.collectAsState()
    val lineage by state.knowledgeLineage.collectAsState()
    val diagnosis by state.knowledgeDiagnosis.collectAsState()
    val busy by state.busy.collectAsState()
    val mappings by state.knowledgeMappings.collectAsState()
    val curricula by state.curricula.collectAsState()

    LaunchedEffect(pointId, selectedTab) {
        when (selectedTab) {
            0 -> {
                state.refreshKnowledgePoint(pointId)
                state.refreshKnowledgeMappings(pointId)
            }
            1 -> state.refreshKnowledgeLineage(pointId)
            else -> state.refreshKnowledgeDiagnosis(pointId)
        }
    }

    fun dismiss() {
        state.closeKnowledgeDetail()
        onDismiss()
    }

    AlertDialog(
        onDismissRequest = ::dismiss,
        title = { Text(detail?.kp?.name?.takeIf { selectedTab == 0 } ?: "知识点 $pointId") },
        text = {
            Column(Modifier.width(560.dp)) {
                TabRow(selectedTabIndex = selectedTab) {
                    Tab(selected = selectedTab == 0, onClick = { selectedTab = 0 }, text = { Text("详情") })
                    Tab(selected = selectedTab == 1, onClick = { selectedTab = 1 }, text = { Text("脉络") })
                    Tab(selected = selectedTab == 2, onClick = { selectedTab = 2 }, text = { Text("诊断") })
                }
                Spacer(Modifier.height(12.dp))
                Column(Modifier.height(460.dp).verticalScroll(rememberScrollState())) {
                    when (selectedTab) {
                        0 -> KnowledgePointContent(state, detail, mappings, curricula, busy, onOpen = { pointId = it }, onRetry = { state.refreshKnowledgePoint(pointId) })
                        1 -> KnowledgeLineageContent(lineage, busy, onOpen = { pointId = it }, onRetry = { state.refreshKnowledgeLineage(pointId) })
                        else -> KnowledgeDiagnosisContent(diagnosis, busy, onOpen = { pointId = it }, onRetry = { state.refreshKnowledgeDiagnosis(pointId) })
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = ::dismiss) { Text("关闭") } },
    )
}

@Composable
private fun KnowledgePointContent(
    state: AppState,
    detail: KnowledgePointDetail?,
    mappings: KpMappingsResponse?,
    curricula: List<Curriculum>,
    busy: Boolean,
    onOpen: (Long) -> Unit,
    onRetry: () -> Unit,
) {
    KnowledgeOnlineContent(available = detail != null, busy = busy, onRetry = onRetry) {
        val value = detail!!
        KnowledgeSection("我的统计") {
            Text("错题 ${value.myStats.mistakeCount} · 未掌握 ${value.myStats.unmasteredCount} · ${value.myStats.status}")
        }
        KnowledgeSection("摘要") { Text(value.summary.ifBlank { "暂无摘要" }) }
        KnowledgeSection("公式") {
            if (value.formulas.isEmpty()) {
                Text("暂无公式")
            } else {
                for (formula in value.formulas) {
                    MathFormula(formula)
                    Spacer(Modifier.height(8.dp))
                }
            }
        }
        KnowledgeSection("示例") {
            Text(if (value.examples.isEmpty()) "暂无示例" else value.examples.joinToString("\n\n"))
        }
        MnemonicSection(state = state, pointId = value.kp.id)
        KnowledgePointLinks("前置", value.prereqs, onOpen)
        KnowledgePointLinks("后继", value.successors, onOpen)
        val curriculumNames = curricula.associate { it.id to it.name }
        KnowledgeSection("其他教材对应") {
            val entries = mappings?.mappings.orEmpty()
            if (entries.isEmpty()) Text("暂无其他教材版本的对应知识点")
            for (entry in entries) {
                TextButton(onClick = { onOpen(entry.kp.id) }) {
                    Text(mappingLabel(entry, entry.kp.curriculumId?.let { curriculumNames[it] }))
                }
            }
        }
        Text("服务端权威详情；脉络与诊断可切换上方标签查看", style = MaterialTheme.typography.bodySmall)
    }
}

@Composable
private fun KnowledgeLineageContent(
    lineage: KnowledgeLineage?,
    busy: Boolean,
    onOpen: (Long) -> Unit,
    onRetry: () -> Unit,
) {
    KnowledgeOnlineContent(available = lineage != null, busy = busy, onRetry = onRetry) {
        val value = lineage!!
        Text("根知识点 ${value.rootId} · 服务端权威脉络", style = MaterialTheme.typography.titleMedium)
        KnowledgeSection("前置依赖（先修方向）") {
            if (value.prereqChain.isEmpty()) {
                Text("暂无关联知识点")
            }
            for (node in value.prereqChain) {
                TextButton(onClick = { onOpen(node.kp.id) }) {
                    Text("层级 ${node.depth} · ${node.kp.name}\n${node.edgeType.ifBlank { "关联" }} · ${node.myStatus}")
                }
            }
        }
        KnowledgeSection("后继应用") {
            if (value.successors.isEmpty()) {
                Text("暂无关联知识点")
            }
            for (node in value.successors) {
                TextButton(onClick = { onOpen(node.kp.id) }) {
                    Text("层级 ${node.depth} · ${node.kp.name}\n${node.edgeType.ifBlank { "关联" }} · ${node.myStatus}")
                }
            }
        }
    }
}

@Composable
private fun KnowledgeDiagnosisContent(
    diagnosis: com.exercitare.shared.model.KnowledgeDiagnosis?,
    busy: Boolean,
    onOpen: (Long) -> Unit,
    onRetry: () -> Unit,
) {
    KnowledgeOnlineContent(available = diagnosis != null, busy = busy, onRetry = onRetry) {
        val value = diagnosis!!
        KnowledgeSection("服务端诊断建议") { Text(value.advice.ifBlank { "暂无建议" }) }
        KnowledgeSection("薄弱前置") {
            if (value.weakPrereqs.isEmpty()) {
                Text("没有识别到薄弱前置知识点")
            }
            for (weak in value.weakPrereqs) {
                TextButton(onClick = { onOpen(weak.kp.id) }) {
                    Text("层级 ${weak.depth} · ${weak.kp.name}\n未掌握 ${weak.unmasteredCount} · 遗忘 ${weak.totalLapses} 次")
                }
            }
        }
    }
}

@Composable
private fun KnowledgeOnlineContent(
    available: Boolean,
    busy: Boolean,
    onRetry: () -> Unit,
    content: @Composable () -> Unit,
) {
    when {
        available -> content()
        busy -> CircularProgressIndicator()
        else -> {
            Text("在线数据加载失败，请检查网络后重试")
            TextButton(onClick = onRetry) { Text("重试") }
        }
    }
}

@Composable
internal fun KnowledgeSection(title: String, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxWidth()) {
        Spacer(Modifier.height(12.dp))
        Text(title, style = MaterialTheme.typography.titleMedium)
        Spacer(Modifier.height(6.dp))
        content()
        HorizontalDivider()
    }
}

@Composable
private fun KnowledgePointLinks(title: String, points: List<KnowledgePoint>, onOpen: (Long) -> Unit) {
    KnowledgeSection(title) {
        if (points.isEmpty()) {
            Text("暂无关联知识点")
        }
        for (point in points) {
            TextButton(onClick = { onOpen(point.id) }) {
                Row { Text(point.name) }
            }
        }
    }
}
