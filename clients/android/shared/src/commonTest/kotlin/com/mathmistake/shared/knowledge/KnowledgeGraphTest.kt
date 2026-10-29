package com.mathmistake.shared.knowledge

import com.mathmistake.shared.model.KnowledgeEdge
import com.mathmistake.shared.model.KnowledgePoint
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

class KnowledgeGraphTest {
    private fun kp(id: Long, level: Int, parent: Long? = null) =
        KnowledgePoint(id = id, name = "k$id", level = level, parentId = parent, subjectId = 1, sortOrder = id.toInt())

    private fun edge(id: Long, from: Long, to: Long, type: String = "PREREQUISITE") =
        KnowledgeEdge(id = id, fromKp = from, toKp = to, type = type)

    // 章 1 → 节 2 → 知识点 10..13；章 3 → 节 4 → 知识点 20
    private val points = listOf(
        kp(1, 1), kp(2, 2, 1), kp(10, 3, 2), kp(11, 3, 2), kp(12, 3, 2), kp(13, 3, 2),
        kp(3, 1), kp(4, 2, 3), kp(20, 3, 4),
    )
    private val edges = listOf(
        edge(1, 10, 11), edge(2, 11, 12), edge(3, 12, 13),
        edge(4, 13, 20, "EXTENDS"), edge(5, 10, 12, "RELATED"),
        edge(6, 10, 11), // 重复
        edge(7, 10, 10), // 自环
        edge(8, 10, 2), // 端点非 level-3
        edge(9, 10, 11, "BOGUS"),
    )

    @Test
    fun buildKeepsOnlyLevel3NodesAndCleanEdges() {
        val g = buildKnowledgeGraph(points, edges)
        assertEquals(setOf(10L, 11, 12, 13, 20), g.nodes.keys)
        assertEquals(5, g.edges.size)
        assertEquals(1L, g.nodes.getValue(10).chapterId)
        assertEquals(3L, g.nodes.getValue(20).chapterId)
    }

    @Test
    fun focusDirectionSeparatesPrerequisitesFromDependents() {
        val g = buildKnowledgeGraph(points, edges)
        val pre = neighborhood(g, 12, 2, FocusDirection.Prerequisites)
        assertEquals(mapOf(12L to 0, 11L to 1, 10L to 2), pre)
        val dep = neighborhood(g, 12, 2, FocusDirection.Dependents)
        assertEquals(mapOf(12L to 0, 13L to 1, 20L to 2), dep)
        // RELATED 仅 Both 遍历
        assertTrue(10L !in neighborhood(g, 12, 1, FocusDirection.Prerequisites))
        assertEquals(setOf(12L, 11L, 13L, 10L), neighborhood(g, 12, 1, FocusDirection.Both).keys)
    }

    @Test
    fun focusHopsAreClampedAndUnknownFocusIsEmpty() {
        val g = buildKnowledgeGraph(points, edges)
        assertEquals(setOf(12L), neighborhood(g, 12, 0, FocusDirection.Both).keys)
        assertTrue(neighborhood(g, 999, 2, FocusDirection.Both).isEmpty())
    }

    @Test
    fun resolveScopes() {
        val g = buildKnowledgeGraph(points, edges)
        val chapter = resolveGraphView(g, GraphScope.Chapter(1)) as GraphView.Ready
        assertEquals(listOf(10L, 11, 12, 13), chapter.nodes.map { it.id })
        assertTrue(chapter.edges.none { it.to == 20L })
        val focus = resolveGraphView(g, GraphScope.Focus(11, 1, FocusDirection.Both)) as GraphView.Ready
        assertEquals(11L, focus.nodes.first().id)
    }

    @Test
    fun largeCatalogRequiresScopeAndScopedViewIsCapped() {
        val big = (1..1600L).map { kp(1000 + it, 3, 2) } + listOf(kp(1, 1), kp(2, 2, 1))
        val g = buildKnowledgeGraph(big, emptyList())
        val all = resolveGraphView(g, GraphScope.All)
        assertIs<GraphView.NeedsScope>(all)
        assertEquals(1600, all.totalNodes)
        val chapter = resolveGraphView(g, GraphScope.Chapter(1)) as GraphView.Ready
        assertEquals(KnowledgeGraphLimits.MAX_RENDER_NODES, chapter.nodes.size)
        assertTrue(chapter.truncated)
        assertEquals(1600, chapter.totalInScope)
    }

    @Test
    fun layoutIsDeterministicFiniteAndRespectsPins() = runTest {
        val g = buildKnowledgeGraph(points, edges)
        val view = resolveGraphView(g, GraphScope.All) as GraphView.Ready
        val pin = mapOf(10L to Vec(0f, 0f))
        val a = layoutGraph(view.nodes, view.edges, pin, iterations = 60)
        val b = layoutGraph(view.nodes, view.edges, pin, iterations = 60)
        assertEquals(a, b)
        assertEquals(Vec(0f, 0f), a.getValue(10))
        assertTrue(a.values.all { it.x.isFinite() && it.y.isFinite() })
        // 无重叠：任意两点距离 > 0
        val ps = a.values.toList()
        for (i in ps.indices) for (j in i + 1 until ps.size) {
            assertTrue(ps[i] != ps[j])
        }
    }

    @Test
    fun layoutHandlesEmptyAndSingle() = runTest {
        assertTrue(layoutGraph(emptyList(), emptyList()).isEmpty())
        val one = layoutGraph(listOf(GraphNode(1, "a", null, null)), emptyList(), iterations = 5)
        assertEquals(1, one.size)
    }

    @Test
    fun transformZoomKeepsFocalPointAndClamps() {
        val t = ViewTransform(1f, 10f, 20f)
        val z = t.zoomAround(2f, 100f, 100f)
        val before = t.toWorld(100f, 100f)
        val after = z.toWorld(100f, 100f)
        assertEquals(before.x, after.x, 0.001f)
        assertEquals(before.y, after.y, 0.001f)
        assertEquals(ViewTransform.MAX_SCALE, t.zoomAround(1000f, 0f, 0f).scale)
        assertEquals(ViewTransform.MIN_SCALE, t.zoomAround(0.0001f, 0f, 0f).scale)
    }

    @Test
    fun fitAndHitTest() {
        val pos = mapOf(1L to Vec(-100f, 0f), 2L to Vec(100f, 0f))
        val t = ViewTransform.fit(pos.values, 400f, 300f)
        val s1 = t.toScreen(pos.getValue(1))
        assertEquals(1L, hitTestNode(pos, t, s1.x + 3, s1.y - 3, 20f))
        assertNull(hitTestNode(pos, t, 200f, 290f, 10f))
    }

    @Test
    fun masteryToneAndAccessibilityLabel() {
        assertEquals(MasteryTone.Untouched, masteryTone(null))
        assertEquals(MasteryTone.HasMistakes, masteryTone(KnowledgeOverlayStat(2, 0)))
        assertEquals(MasteryTone.Weak, masteryTone(KnowledgeOverlayStat(2, 1)))
        val g = buildKnowledgeGraph(points, edges)
        val label = nodeAccessibilityLabel(g.nodes.getValue(11), KnowledgeOverlayStat(2, 1), g.edges)
        assertTrue("前置 1 个" in label && "后继 1 个" in label && "薄弱" in label)
        assertFalse("未练习" in label)
    }
}
