package com.mathmistake.shared.knowledge

import com.mathmistake.shared.model.KnowledgeEdge
import com.mathmistake.shared.model.KnowledgePoint
import kotlinx.coroutines.ensureActive
import kotlin.coroutines.coroutineContext
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * 知识图谱网络视图的纯算法（无 Compose 依赖，commonMain 可单测）：
 * 建图（level-3 知识点 + PREREQUISITE/RELATED/EXTENDS 边）→ 范围裁剪（全量/章/聚焦 N 跳）→ 力导向布局 → 视口变换。
 */

object EdgeType {
    const val PREREQUISITE = "PREREQUISITE"
    const val RELATED = "RELATED"
    const val EXTENDS = "EXTENDS"
    val all = setOf(PREREQUISITE, RELATED, EXTENDS)
}

data class GraphNode(val id: Long, val name: String, val chapterId: Long?, val subjectId: Int?)

/** from → to；PREREQUISITE 语义：from 是 to 的前置。 */
data class GraphEdge(val from: Long, val to: Long, val type: String)

data class KnowledgeGraph(val nodes: Map<Long, GraphNode>, val edges: List<GraphEdge>)

/** 聚焦方向：Prerequisites = 沿前置链向上游；Dependents = 向下游（后继）；Both = 双向（含 RELATED）。 */
enum class FocusDirection { Both, Prerequisites, Dependents }

sealed interface GraphScope {
    data object All : GraphScope
    data class Chapter(val chapterId: Long) : GraphScope
    data class Focus(val kpId: Long, val hops: Int = 2, val direction: FocusDirection = FocusDirection.Both) : GraphScope
}

sealed interface GraphView {
    /** 全量节点数超过 [KnowledgeGraphLimits.FULL_GRAPH_MAX_NODES]：必须先选章或聚焦。 */
    data class NeedsScope(val totalNodes: Int) : GraphView

    data class Ready(
        val nodes: List<GraphNode>,
        val edges: List<GraphEdge>,
        /** 范围内节点超过渲染上限被截断（按距离聚焦点/章内顺序保留）。 */
        val truncated: Boolean,
        val totalInScope: Int,
    ) : GraphView
}

object KnowledgeGraphLimits {
    const val FULL_GRAPH_MAX_NODES = 300
    const val MAX_RENDER_NODES = 300
    const val MAX_HOPS = 5
}

/**
 * 建图：仅保留 level==3 的知识点；`points` 应传入全部层级（用于上溯所属章），
 * 但只有 [eligible] 的点成为节点（默认 level==3；调用方已按教材筛选）。
 * 边：两端都在节点集内、类型合法、非自环，按 (from,to,type) 去重。
 */
fun buildKnowledgeGraph(points: List<KnowledgePoint>, edges: List<KnowledgeEdge>): KnowledgeGraph {
    val byId = points.associateBy { it.id }
    fun chapterOf(p: KnowledgePoint): Long? {
        var cur: KnowledgePoint? = p
        var guard = 0
        while (cur != null && guard++ < 16) {
            if (cur.level == 1) return cur.id
            cur = cur.parentId?.let { byId[it] }
        }
        return null
    }
    val nodes = points.filter { it.level == 3 }
        .sortedWith(compareBy({ it.sortOrder ?: Int.MAX_VALUE }, { it.id }))
        .associate { it.id to GraphNode(it.id, it.name, chapterOf(it), it.subjectId) }
    val seen = HashSet<Triple<Long, Long, String>>()
    val kept = ArrayList<GraphEdge>()
    for (e in edges) {
        val from = e.fromKp ?: continue
        val to = e.toKp ?: continue
        val type = e.type ?: continue
        if (from == to || type !in EdgeType.all) continue
        if (from !in nodes || to !in nodes) continue
        if (seen.add(Triple(from, to, type))) kept += GraphEdge(from, to, type)
    }
    return KnowledgeGraph(nodes, kept)
}

/** 章列表（供章筛选）：仅包含有 level-3 节点的章，按出现顺序。 */
fun chaptersOf(points: List<KnowledgePoint>, graph: KnowledgeGraph): List<KnowledgePoint> {
    val used = graph.nodes.values.mapNotNull { it.chapterId }.toSet()
    return points.filter { it.level == 1 && it.id in used }
        .sortedWith(compareBy({ it.sortOrder ?: Int.MAX_VALUE }, { it.id }))
}

/**
 * 聚焦邻域：从 kpId 出发 BFS，返回 节点 → 跳数。
 * Prerequisites/Dependents 仅沿 PREREQUISITE 与 EXTENDS（EXTENDS 的 to 建立在 from 之上，方向同 PREREQUISITE）；
 * RELATED 无方向，只在 Both 中遍历。
 */
fun neighborhood(graph: KnowledgeGraph, kpId: Long, hops: Int, direction: FocusDirection): Map<Long, Int> {
    if (kpId !in graph.nodes) return emptyMap()
    val maxHops = hops.coerceIn(0, KnowledgeGraphLimits.MAX_HOPS)
    val forward = HashMap<Long, MutableList<Long>>() // 当前方向下的邻接表
    for (e in graph.edges) {
        val directed = e.type != EdgeType.RELATED
        when (direction) {
            FocusDirection.Both -> {
                forward.getOrPut(e.from) { ArrayList() } += e.to
                forward.getOrPut(e.to) { ArrayList() } += e.from
            }
            FocusDirection.Dependents -> if (directed) forward.getOrPut(e.from) { ArrayList() } += e.to
            FocusDirection.Prerequisites -> if (directed) forward.getOrPut(e.to) { ArrayList() } += e.from
        }
    }
    val dist = LinkedHashMap<Long, Int>()
    dist[kpId] = 0
    val queue = ArrayDeque<Long>()
    queue.add(kpId)
    while (queue.isNotEmpty()) {
        val cur = queue.removeFirst()
        val d = dist.getValue(cur)
        if (d >= maxHops) continue
        for (next in forward[cur].orEmpty().sorted()) {
            if (next !in dist) {
                dist[next] = d + 1
                queue.add(next)
            }
        }
    }
    return dist
}

/** 按范围裁剪；大目录（>300 节点）的 All 范围返回 NeedsScope，超渲染上限的范围按序截断。 */
fun resolveGraphView(graph: KnowledgeGraph, scope: GraphScope): GraphView {
    val ordered: List<Long> = when (scope) {
        GraphScope.All -> {
            if (graph.nodes.size > KnowledgeGraphLimits.FULL_GRAPH_MAX_NODES) {
                return GraphView.NeedsScope(graph.nodes.size)
            }
            graph.nodes.keys.toList()
        }
        is GraphScope.Chapter -> graph.nodes.values.filter { it.chapterId == scope.chapterId }.map { it.id }
        is GraphScope.Focus ->
            neighborhood(graph, scope.kpId, scope.hops, scope.direction).entries
                .sortedWith(compareBy({ it.value }, { it.key })).map { it.key }
    }
    val total = ordered.size
    val kept = ordered.take(KnowledgeGraphLimits.MAX_RENDER_NODES)
    val keptSet = kept.toHashSet()
    return GraphView.Ready(
        nodes = kept.mapNotNull { graph.nodes[it] },
        edges = graph.edges.filter { it.from in keptSet && it.to in keptSet },
        truncated = total > kept.size,
        totalInScope = total,
    )
}

data class Vec(val x: Float, val y: Float)

/**
 * Fruchterman–Reingold 力导向布局（确定性：初始位置为按序号的螺旋，不用随机数）。
 * O(iterations · n²)，n ≤ 300 时约 1e7 次运算；挂起点每轮迭代检查取消，应在 Dispatchers.Default 运行。
 * [pinned] 节点固定在给定位置（聚焦点、用户拖动过的点）。
 */
suspend fun layoutGraph(
    nodes: List<GraphNode>,
    edges: List<GraphEdge>,
    pinned: Map<Long, Vec> = emptyMap(),
    iterations: Int = 150,
): Map<Long, Vec> {
    val n = nodes.size
    if (n == 0) return emptyMap()
    val index = HashMap<Long, Int>(n * 2)
    nodes.forEachIndexed { i, node -> index[node.id] = i }
    val side = sqrt(n.toFloat()) * 120f + 200f
    val k = sqrt(side * side / n)
    val px = FloatArray(n)
    val py = FloatArray(n)
    val fixed = BooleanArray(n)
    for (i in 0 until n) {
        val r = 40f + 22f * sqrt(i.toFloat()) * 3f
        val a = i * 2.399963f // 黄金角
        px[i] = r * cos(a)
        py[i] = r * sin(a)
        pinned[nodes[i].id]?.let { px[i] = it.x; py[i] = it.y; fixed[i] = true }
    }
    val es = edges.mapNotNull { e ->
        val a = index[e.from]
        val b = index[e.to]
        if (a == null || b == null) null else a to b
    }
    val dx = FloatArray(n)
    val dy = FloatArray(n)
    var temp = side / 8f
    val cooling = temp / (iterations + 1)
    for (iter in 0 until iterations) {
        coroutineContext.ensureActive()
        dx.fill(0f); dy.fill(0f)
        for (i in 0 until n) {
            for (j in i + 1 until n) {
                var ddx = px[i] - px[j]
                var ddy = py[i] - py[j]
                var d2 = ddx * ddx + ddy * ddy
                if (d2 < 0.01f) { ddx = 0.1f * ((i - j) % 3 + 1); ddy = 0.1f; d2 = ddx * ddx + ddy * ddy }
                val d = sqrt(d2)
                val f = k * k / d / d // 斥力 k²/d，除以 d 得到单位向量分量
                dx[i] += ddx * f; dy[i] += ddy * f
                dx[j] -= ddx * f; dy[j] -= ddy * f
            }
        }
        for ((a, b) in es) {
            val ddx = px[a] - px[b]
            val ddy = py[a] - py[b]
            val d = max(sqrt(ddx * ddx + ddy * ddy), 0.01f)
            val f = d / k // 引力 d²/k，除以 d
            dx[a] -= ddx * f; dy[a] -= ddy * f
            dx[b] += ddx * f; dy[b] += ddy * f
        }
        for (i in 0 until n) {
            if (fixed[i]) continue
            // 轻微向心力避免孤立点飘远
            dx[i] -= px[i] * 0.01f
            dy[i] -= py[i] * 0.01f
            val len = max(sqrt(dx[i] * dx[i] + dy[i] * dy[i]), 0.01f)
            val step = min(len, temp)
            px[i] += dx[i] / len * step
            py[i] += dy[i] / len * step
        }
        temp -= cooling
    }
    return nodes.indices.associate { nodes[it].id to Vec(px[it], py[it]) }
}

/** 世界坐标 → 屏幕：screen = world * scale + offset。 */
data class ViewTransform(val scale: Float = 1f, val offsetX: Float = 0f, val offsetY: Float = 0f) {
    fun toScreen(p: Vec) = Vec(p.x * scale + offsetX, p.y * scale + offsetY)
    fun toWorld(x: Float, y: Float) = Vec((x - offsetX) / scale, (y - offsetY) / scale)

    fun panBy(dx: Float, dy: Float) = copy(offsetX = offsetX + dx, offsetY = offsetY + dy)

    /** 以屏幕点 (fx, fy) 为不动点缩放。 */
    fun zoomAround(factor: Float, fx: Float, fy: Float): ViewTransform {
        val newScale = (scale * factor).coerceIn(MIN_SCALE, MAX_SCALE)
        val real = newScale / scale
        return ViewTransform(newScale, fx - (fx - offsetX) * real, fy - (fy - offsetY) * real)
    }

    companion object {
        const val MIN_SCALE = 0.1f
        const val MAX_SCALE = 6f

        /** 让所有点落入 width×height 视口（留 margin），缩放不超过 1.5。 */
        fun fit(points: Collection<Vec>, width: Float, height: Float, margin: Float = 48f): ViewTransform {
            if (points.isEmpty() || width <= 0f || height <= 0f) return ViewTransform(1f, width / 2, height / 2)
            val minX = points.minOf { it.x }; val maxX = points.maxOf { it.x }
            val minY = points.minOf { it.y }; val maxY = points.maxOf { it.y }
            val w = max(maxX - minX, 1f)
            val h = max(maxY - minY, 1f)
            val s = min((width - 2 * margin) / w, (height - 2 * margin) / h).coerceIn(MIN_SCALE, 1.5f)
            val cx = (minX + maxX) / 2
            val cy = (minY + maxY) / 2
            return ViewTransform(s, width / 2 - cx * s, height / 2 - cy * s)
        }
    }
}

/** 命中测试：返回屏幕点 (x,y) 半径 [radiusPx] 内最近的节点 id。 */
fun hitTestNode(positions: Map<Long, Vec>, t: ViewTransform, x: Float, y: Float, radiusPx: Float): Long? {
    var best: Long? = null
    var bestD = radiusPx * radiusPx
    for ((id, p) in positions) {
        val s = t.toScreen(p)
        val d = (s.x - x) * (s.x - x) + (s.y - y) * (s.y - y)
        if (d <= bestD) { bestD = d; best = id }
    }
    return best
}

enum class MasteryTone { Untouched, HasMistakes, Weak }

/** 与列表视图一致的本地降级染色；无统计 = Untouched。 */
fun masteryTone(stat: KnowledgeOverlayStat?): MasteryTone = when {
    stat == null || stat.mistakeCount == 0 -> MasteryTone.Untouched
    stat.unmasteredCount > 0 -> MasteryTone.Weak
    else -> MasteryTone.HasMistakes
}

/** 无障碍朗读：节点名 + 掌握情况 + 前置/后继数量。 */
fun nodeAccessibilityLabel(node: GraphNode, stat: KnowledgeOverlayStat?, edges: List<GraphEdge>): String {
    val pre = edges.count { it.type == EdgeType.PREREQUISITE && it.to == node.id }
    val dep = edges.count { it.type == EdgeType.PREREQUISITE && it.from == node.id }
    val mastery = when (masteryTone(stat)) {
        MasteryTone.Untouched -> "未练习"
        MasteryTone.HasMistakes -> "有错题，已掌握"
        MasteryTone.Weak -> "薄弱，未掌握 ${stat?.unmasteredCount ?: 0} 题"
    }
    return "${node.name}，$mastery，前置 $pre 个，后继 $dep 个"
}
