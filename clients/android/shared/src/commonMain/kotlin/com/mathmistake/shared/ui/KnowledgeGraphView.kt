package com.mathmistake.shared.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.mathmistake.shared.knowledge.EdgeType
import com.mathmistake.shared.knowledge.FocusDirection
import com.mathmistake.shared.knowledge.GraphScope
import com.mathmistake.shared.knowledge.GraphView
import com.mathmistake.shared.knowledge.KnowledgeGraph
import com.mathmistake.shared.knowledge.KnowledgeGraphLimits
import com.mathmistake.shared.knowledge.KnowledgeNode
import com.mathmistake.shared.knowledge.KnowledgeOverlayStat
import com.mathmistake.shared.knowledge.MasteryTone
import com.mathmistake.shared.knowledge.SubjectTree
import com.mathmistake.shared.knowledge.Vec
import com.mathmistake.shared.knowledge.ViewTransform
import com.mathmistake.shared.knowledge.buildKnowledgeGraph
import com.mathmistake.shared.knowledge.chaptersOf
import com.mathmistake.shared.knowledge.hitTestNode
import com.mathmistake.shared.knowledge.layoutGraph
import com.mathmistake.shared.knowledge.masteryTone
import com.mathmistake.shared.knowledge.nodeAccessibilityLabel
import com.mathmistake.shared.knowledge.resolveGraphView
import com.mathmistake.shared.model.KnowledgeEdge
import com.mathmistake.shared.model.KnowledgePoint
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private const val NODE_RADIUS_DP = 14f

private fun flattenPoints(forest: List<SubjectTree>): List<KnowledgePoint> {
    fun walk(nodes: List<KnowledgeNode>): List<KnowledgePoint> = nodes.flatMap { listOf(it.point) + walk(it.children) }
    return forest.flatMap { walk(it.roots) }
}

/**
 * 知识图谱网络视图：level-3 知识点为节点，PREREQUISITE（实线箭头）/ RELATED（虚线）/ EXTENDS（点线）为边。
 * 数据来自已按教材筛选的本地 forest；布局在 Dispatchers.Default 计算；点击节点弹知识点详情。
 */
@Composable
fun KnowledgeGraphView(
    forest: List<SubjectTree>,
    edges: List<KnowledgeEdge>,
    overlay: Map<Long, KnowledgeOverlayStat>,
    onOpenDetail: (Long) -> Unit,
) {
    val points = remember(forest) { flattenPoints(forest) }
    val graph: KnowledgeGraph = remember(points, edges) { buildKnowledgeGraph(points, edges) }
    val chapters = remember(points, graph) { chaptersOf(points, graph) }

    var scope by remember(graph) { mutableStateOf<GraphScope>(GraphScope.All) }
    var query by remember { mutableStateOf("") }
    var focusHops by remember { mutableStateOf(2) }
    var focusDir by remember { mutableStateOf(FocusDirection.Both) }

    val effectiveScope = (scope as? GraphScope.Focus)?.copy(hops = focusHops, direction = focusDir) ?: scope
    val view = remember(graph, effectiveScope) { resolveGraphView(graph, effectiveScope) }

    Column(Modifier.fillMaxSize()) {
        Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            FilterChip(
                selected = scope is GraphScope.All,
                onClick = { scope = GraphScope.All },
                label = { Text("全部") },
            )
            for (c in chapters) {
                FilterChip(
                    selected = (scope as? GraphScope.Chapter)?.chapterId == c.id,
                    onClick = { scope = GraphScope.Chapter(c.id) },
                    label = { Text(c.name) },
                )
            }
        }
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            label = { Text("搜索知识点并聚焦") },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
        )
        if (query.isNotBlank()) {
            val matches = remember(query, graph) {
                graph.nodes.values.filter { it.name.contains(query.trim(), ignoreCase = true) }.take(6)
            }
            Row(Modifier.horizontalScroll(rememberScrollState())) {
                for (m in matches) {
                    TextButton(onClick = {
                        scope = GraphScope.Focus(m.id)
                        query = ""
                    }) { Text(m.name) }
                }
                if (matches.isEmpty()) Text("无匹配", style = MaterialTheme.typography.bodySmall)
            }
        }
        (scope as? GraphScope.Focus)?.let { focus ->
            Row(
                Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("聚焦：${graph.nodes[focus.kpId]?.name ?: focus.kpId}", style = MaterialTheme.typography.labelLarge)
                for ((dir, label) in listOf(
                    FocusDirection.Both to "双向",
                    FocusDirection.Prerequisites to "前置",
                    FocusDirection.Dependents to "后继",
                )) {
                    FilterChip(selected = focusDir == dir, onClick = { focusDir = dir }, label = { Text(label) })
                }
                for (h in 1..3) {
                    FilterChip(selected = focusHops == h, onClick = { focusHops = h }, label = { Text("${h}跳") })
                }
                OutlinedButton(onClick = { scope = GraphScope.All }) { Text("退出聚焦") }
            }
        }
        when (view) {
            is GraphView.NeedsScope -> Text(
                "共 ${view.totalNodes} 个知识点，超过 ${KnowledgeGraphLimits.FULL_GRAPH_MAX_NODES} 个，请选择章或搜索知识点聚焦后查看网络图。",
                style = MaterialTheme.typography.bodyMedium,
                modifier = Modifier.padding(vertical = 12.dp),
            )
            is GraphView.Ready -> {
                if (view.truncated) {
                    Text(
                        "范围内共 ${view.totalInScope} 个知识点，仅显示 ${view.nodes.size} 个；请缩小范围。",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                    )
                }
                if (view.nodes.isEmpty()) {
                    Text("该范围内没有 level-3 知识点", style = MaterialTheme.typography.bodySmall)
                } else {
                    GraphCanvas(
                        view = view,
                        focusId = (scope as? GraphScope.Focus)?.kpId,
                        overlay = overlay,
                        onTapNode = onOpenDetail,
                        onLongPressNode = { scope = GraphScope.Focus(it) },
                    )
                }
            }
        }
    }
}

@Composable
private fun GraphCanvas(
    view: GraphView.Ready,
    focusId: Long?,
    overlay: Map<Long, KnowledgeOverlayStat>,
    onTapNode: (Long) -> Unit,
    onLongPressNode: (Long) -> Unit,
) {
    var positions by remember(view) { mutableStateOf<Map<Long, Vec>>(emptyMap()) }
    var transform by remember(view) { mutableStateOf(ViewTransform()) }
    var size by remember { mutableStateOf(Offset.Zero) }
    var fitted by remember(view) { mutableStateOf(false) }

    LaunchedEffect(view, focusId) {
        val pins = if (focusId != null) mapOf(focusId to Vec(0f, 0f)) else emptyMap()
        positions = withContext(Dispatchers.Default) { layoutGraph(view.nodes, view.edges, pins) }
        fitted = false
    }
    LaunchedEffect(positions, size, fitted) {
        if (!fitted && positions.isNotEmpty() && size.x > 0f) {
            transform = ViewTransform.fit(positions.values, size.x, size.y)
            fitted = true
        }
    }

    val density = androidx.compose.ui.platform.LocalDensity.current
    val radiusPx = NODE_RADIUS_DP * density.density
    val touchSlop = LocalViewConfiguration.current.touchSlop
    val longPressMs = LocalViewConfiguration.current.longPressTimeoutMillis
    val textMeasurer = rememberTextMeasurer()
    val colors = MaterialTheme.colorScheme
    val currentPositions by rememberUpdatedState(positions)
    val currentTransform by rememberUpdatedState(transform)
    val nodesById = remember(view) { view.nodes.associateBy { it.id } }
    val a11y = remember(view, overlay) {
        view.nodes.map { it.id to nodeAccessibilityLabel(it, overlay[it.id], view.edges) }
    }

    Column(Modifier.fillMaxSize()) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            OutlinedButton(onClick = { transform = transform.zoomAround(1.25f, size.x / 2, size.y / 2) }) { Text("放大") }
            OutlinedButton(onClick = { transform = transform.zoomAround(0.8f, size.x / 2, size.y / 2) }) { Text("缩小") }
            OutlinedButton(onClick = { fitted = false }) { Text("适应") }
            Text("${view.nodes.size} 点 / ${view.edges.size} 边", style = MaterialTheme.typography.bodySmall)
        }
        LegendRow()
        Box(Modifier.fillMaxSize()) {
            Canvas(
                Modifier
                    .fillMaxSize()
                    .semantics {
                        contentDescription = "知识图谱网络图，共 ${view.nodes.size} 个知识点；可双指缩放、拖动平移，点击节点查看详情，长按节点聚焦"
                        customActions = a11y.map { (id, label) ->
                            CustomAccessibilityAction(label) { onTapNode(id); true }
                        } + a11y.map { (id, label) ->
                            CustomAccessibilityAction("聚焦：$label") { onLongPressNode(id); true }
                        }
                    }
                    .pointerInput(Unit) {
                        // 滚轮缩放（桌面）
                        awaitPointerEventScopeLoop { event ->
                            if (event.type == PointerEventType.Scroll) {
                                val dy = event.changes.firstOrNull()?.scrollDelta?.y ?: 0f
                                val p = event.changes.first().position
                                if (dy != 0f) {
                                    transform = currentTransform.zoomAround(if (dy < 0) 1.1f else 0.9f, p.x, p.y)
                                    event.changes.forEach { it.consume() }
                                }
                            }
                        }
                    }
                    .pointerInput(Unit) {
                        // 单指：拖节点或平移；双指：缩放+平移；位移小于 touchSlop 的抬起视为点击
                        awaitEachGesture {
                            val down = awaitFirstDown(requireUnconsumed = false)
                            var dragged = hitTestNode(currentPositions, currentTransform, down.position.x, down.position.y, radiusPx * 1.6f)
                            val tapCandidate = dragged
                            var moved = 0f
                            while (true) {
                                val event = awaitPointerEvent()
                                if (event.changes.all { it.changedToUp() }) {
                                    val held = event.changes.first().uptimeMillis - down.uptimeMillis
                                    if (moved < touchSlop && tapCandidate != null) {
                                        if (held >= longPressMs) onLongPressNode(tapCandidate) else onTapNode(tapCandidate)
                                    }
                                    break
                                }
                                if (event.type == PointerEventType.Scroll) continue
                                if (event.changes.size >= 2) {
                                    dragged = null
                                    val zoom = event.calculateZoom()
                                    val c = event.calculateCentroid()
                                    val pan = event.calculatePan()
                                    transform = currentTransform.zoomAround(zoom, c.x, c.y).panBy(pan.x, pan.y)
                                    moved += touchSlop
                                } else {
                                    val ch = event.changes.first()
                                    val d = ch.positionChange()
                                    moved += kotlin.math.abs(d.x) + kotlin.math.abs(d.y)
                                    if (moved >= touchSlop) {
                                        val id = dragged
                                        if (id != null) {
                                            val t = currentTransform
                                            val old = currentPositions[id]
                                            if (old != null) {
                                                positions = currentPositions + (id to Vec(old.x + d.x / t.scale, old.y + d.y / t.scale))
                                            }
                                        } else {
                                            transform = currentTransform.panBy(d.x, d.y)
                                        }
                                    }
                                }
                                event.changes.forEach { if (it.positionChange() != Offset.Zero) it.consume() }
                            }
                        }
                    },
            ) {
                size = Offset(this.size.width, this.size.height)
                drawGraph(view, positions, transform, focusId, overlay, nodesById, textMeasurer, colors.primary, colors.error, colors.outline, colors.onSurface, colors.tertiary, colors.secondary, radiusPx)
            }
        }
    }
}

private suspend fun androidx.compose.ui.input.pointer.PointerInputScope.awaitPointerEventScopeLoop(
    onEvent: (androidx.compose.ui.input.pointer.PointerEvent) -> Unit,
) {
    awaitPointerEventScope {
        while (true) onEvent(awaitPointerEvent())
    }
}

@Composable
private fun LegendRow() {
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Text("● 未练习", color = MaterialTheme.colorScheme.outline, style = MaterialTheme.typography.labelSmall)
        Text("● 有错题", color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelSmall)
        Text("● 薄弱", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.labelSmall)
        Text("→前置 ┄相关 ⋯扩展", style = MaterialTheme.typography.labelSmall)
    }
}

private fun androidx.compose.ui.graphics.drawscope.DrawScope.drawGraph(
    view: GraphView.Ready,
    positions: Map<Long, Vec>,
    t: ViewTransform,
    focusId: Long?,
    overlay: Map<Long, KnowledgeOverlayStat>,
    nodes: Map<Long, com.mathmistake.shared.knowledge.GraphNode>,
    measurer: TextMeasurer,
    primary: Color,
    error: Color,
    outline: Color,
    onSurface: Color,
    prereqColor: Color,
    extendsColor: Color,
    radius: Float,
) {
    val r = radius * t.scale.coerceIn(0.6f, 1.4f)
    for (e in view.edges) {
        val a = positions[e.from]?.let(t::toScreen) ?: continue
        val b = positions[e.to]?.let(t::toScreen) ?: continue
        val (color, effect) = when (e.type) {
            EdgeType.PREREQUISITE -> prereqColor to null
            EdgeType.RELATED -> outline to PathEffect.dashPathEffect(floatArrayOf(10f, 8f))
            else -> extendsColor to PathEffect.dashPathEffect(floatArrayOf(2f, 8f))
        }
        drawLine(color, Offset(a.x, a.y), Offset(b.x, b.y), strokeWidth = 2f, cap = StrokeCap.Round, pathEffect = effect)
        if (e.type != EdgeType.RELATED) {
            // 箭头：在 to 端节点圆外
            val dx = b.x - a.x
            val dy = b.y - a.y
            val len = kotlin.math.sqrt(dx * dx + dy * dy)
            if (len > r * 2) {
                val ux = dx / len
                val uy = dy / len
                val tip = Offset(b.x - ux * r, b.y - uy * r)
                val base = Offset(tip.x - ux * 12f, tip.y - uy * 12f)
                val l = Offset(base.x - uy * 5f, base.y + ux * 5f)
                val rr = Offset(base.x + uy * 5f, base.y - ux * 5f)
                drawLine(color, tip, l, strokeWidth = 2f)
                drawLine(color, tip, rr, strokeWidth = 2f)
            }
        }
    }
    val showLabels = t.scale >= 0.5f || view.nodes.size <= 40
    for (n in view.nodes) {
        val p = positions[n.id]?.let(t::toScreen) ?: continue
        val color = when (masteryTone(overlay[n.id])) {
            MasteryTone.Untouched -> outline
            MasteryTone.HasMistakes -> primary
            MasteryTone.Weak -> error
        }
        val center = Offset(p.x, p.y)
        drawCircle(color, r, center)
        if (n.id == focusId) drawCircle(onSurface, r + 4f, center, style = Stroke(width = 3f))
        if (showLabels) {
            val layout = measurer.measure(
                nodes[n.id]?.name ?: "",
                androidx.compose.ui.text.TextStyle(fontSize = 11.sp, color = onSurface),
                maxLines = 1,
                overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
                constraints = androidx.compose.ui.unit.Constraints(maxWidth = 120 * 3),
            )
            drawText(layout, topLeft = Offset(p.x - layout.size.width / 2f, p.y + r + 2f))
        }
    }
}
