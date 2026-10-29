package com.mathmistake.shared.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import com.mathmistake.shared.knowledge.KnowledgeNode
import com.mathmistake.shared.knowledge.KnowledgeOverlayStat
import com.mathmistake.shared.model.KnowledgeEdge

/**
 * 知识图谱屏（数据全走本地库：catalog 仅下行 + mistakes 染色，断网可用，§5.3/§9.3）：
 * 学科 → 知识点树（level 1章/2节/3知识点 缩进展示）+ 染色
 * （本地降级版：kp_id → 错题数/未掌握数；服务端 GetTree 的 WEAK 染色为权威）。
 * knowledge_edges 有数据时展示前置关系（PREREQUISITE）。
 */
@Composable
fun KnowledgeScreen(state: AppState) {
    val forest by state.knowledgeForest.collectAsState()
    val overlay by state.knowledgeOverlay.collectAsState()
    val edges by state.knowledgeEdges.collectAsState()
    var detailPointId by remember { mutableStateOf<Long?>(null) }
    var graphMode by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) { state.refreshKnowledge() }

    if (forest.isEmpty()) {
        Column(Modifier.fillMaxSize().padding(16.dp)) {
            Text("知识图谱", style = MaterialTheme.typography.headlineSmall)
            Spacer(Modifier.height(8.dp))
            Text(
                "学科目录未同步（catalog 域经 sync 下行后可用，ARCHITECTURE.md §4.5）",
                style = MaterialTheme.typography.bodySmall,
            )
        }
        return
    }

    // 前置关系索引：to_kp → 前置知识点名（PREREQUISITE：from_kp 是 to_kp 的前置）
    val kpNames = kpNamesOf(forest)
    val prerequisites: Map<Long, List<String>> = edges
        .filter { it.type == "PREREQUISITE" && it.fromKp != null && it.toKp != null }
        .groupBy({ it.toKp!! }, { kpNames[it.fromKp] ?: it.fromKp.toString() })

    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (!graphMode) Button(onClick = {}) { Text("列表") } else OutlinedButton(onClick = { graphMode = false }) { Text("列表") }
        if (graphMode) Button(onClick = {}) { Text("网络图") } else OutlinedButton(onClick = { graphMode = true }) { Text("网络图") }
    }
    if (graphMode) {
        KnowledgeGraphView(forest, edges, overlay, onOpenDetail = { detailPointId = it })
    } else LazyColumn(Modifier.fillMaxSize()) {
        for (tree in forest) {
            item(key = "subject-${tree.subject.id}") {
                Text(tree.subject.name, style = MaterialTheme.typography.titleLarge)
                Spacer(Modifier.height(4.dp))
            }
            items(flatten(tree.roots), key = { "kp-${it.first.point.id}" }) { (node, depth) ->
                KnowledgeNodeRow(
                    node,
                    depth,
                    overlay[node.point.id],
                    prerequisites[node.point.id].orEmpty(),
                    onOpen = { detailPointId = node.point.id },
                )
            }
            item(key = "spacer-${tree.subject.id}") { Spacer(Modifier.height(12.dp)) }
        }
    }
    detailPointId?.let { id ->
        KnowledgeDetailDialog(state = state, initialPointId = id, onDismiss = { detailPointId = null })
    }
}

/** 深度优先压平树（携带缩进深度），LazyColumn 逐项渲染。 */
private fun flatten(roots: List<KnowledgeNode>, depth: Int = 0): List<Pair<KnowledgeNode, Int>> =
    roots.flatMap { listOf(it to depth) + flatten(it.children, depth + 1) }

private fun kpNamesOf(forest: List<com.mathmistake.shared.knowledge.SubjectTree>): Map<Long, String> =
    forest.flatMap { flatten(it.roots) }.associate { (node, _) -> node.point.id to node.point.name }

@Composable
private fun KnowledgeNodeRow(
    node: KnowledgeNode,
    depth: Int,
    stat: KnowledgeOverlayStat?,
    prerequisites: List<String>,
    onOpen: () -> Unit,
) {
    Column(
        Modifier
            .fillMaxWidth()
            .clickable(onClick = onOpen)
            .padding(start = (depth * 16).dp, top = 2.dp, bottom = 2.dp),
    ) {
        Text(
            node.point.name,
            style = when (node.point.level) {
                1 -> MaterialTheme.typography.titleMedium // 章
                2 -> MaterialTheme.typography.titleSmall // 节
                else -> MaterialTheme.typography.bodyMedium // 知识点
            },
            color = overlayColor(stat),
        )
        if (stat != null) {
            Text(
                "错题 ${stat.mistakeCount} · 未掌握 ${stat.unmasteredCount}",
                style = MaterialTheme.typography.bodySmall,
                color = overlayColor(stat),
            )
        }
        if (prerequisites.isNotEmpty()) {
            Text(
                "前置：${prerequisites.joinToString("、")}",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.secondary,
            )
        }
    }
}

/**
 * 染色（对齐 iOS my_status 语义的本地降级版）：
 * 无错题=UNTOUCHED（灰）；有错题且全掌握=HAS_MISTAKES（主色）；有未掌握=WEAK（错误色）。
 */
@Composable
private fun overlayColor(stat: KnowledgeOverlayStat?): Color = when {
    stat == null -> MaterialTheme.colorScheme.onSurfaceVariant
    stat.unmasteredCount > 0 -> MaterialTheme.colorScheme.error
    else -> MaterialTheme.colorScheme.primary
}
