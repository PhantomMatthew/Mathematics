package com.mathmistake.shared.knowledge

import com.mathmistake.shared.model.KnowledgePoint
import com.mathmistake.shared.model.Mistake
import com.mathmistake.shared.model.Subject

/**
 * 知识图谱纯函数组装（无副作用，便于单测；语义对齐 iOS GRDBLocalStore+Queries.swift）。
 * 数据全部来自本地库（catalog 仅下行，断网可用，协议 §9.3）。
 */

/** 知识点树节点（等价 proto KnowledgeNode 树）。 */
data class KnowledgeNode(
    val point: KnowledgePoint,
    val children: List<KnowledgeNode> = emptyList(),
)

/** 学科 → 知识点树。 */
data class SubjectTree(
    val subject: Subject,
    val roots: List<KnowledgeNode> = emptyList(),
)

/** 染色统计：kp_id → 错题数/未掌握数。 */
data class KnowledgeOverlayStat(
    val mistakeCount: Int = 0,
    val unmasteredCount: Int = 0,
)

/** 学科/知识点排序：sort_order 优先，id 兜底（对齐 iOS kpSort）。 */
private fun <T> bySortOrder(sortOrder: (T) -> Int?, id: (T) -> Long): Comparator<T> =
    compareBy({ sortOrder(it) ?: Int.MAX_VALUE }, { id(it) })

/**
 * 按用户选择的教材版本（subject_id → curriculum_id）筛选知识点：
 * 某学科无选择、或所选版本在该学科下没有任何知识点时回退该学科全部（不报错、不默认任何版本）。
 */
fun filterByCurriculum(points: List<KnowledgePoint>, selection: Map<Int, Int>): List<KnowledgePoint> {
    if (selection.isEmpty()) return points
    val keepAll = selection.filter { (subjectId, curriculumId) ->
        points.none { it.subjectId == subjectId && it.curriculumId == curriculumId }
    }.keys
    return points.filter { p ->
        val chosen = p.subjectId?.let { selection[it] }
        chosen == null || p.subjectId in keepAll || p.curriculumId == chosen
    }
}

/**
 * 学科 → 知识点树（parent_id 自关联展开）：
 * 父节点缺失或父节点不属于本学科的点挂到顶级（宽松兜底，不丢数据，协议 §10）。
 */
fun buildForest(
    subjects: List<Subject>,
    allPoints: List<KnowledgePoint>,
    curriculumSelection: Map<Int, Int> = emptyMap(),
): List<SubjectTree> {
    val points = filterByCurriculum(allPoints, curriculumSelection)
    val pointSort = bySortOrder<KnowledgePoint>({ it.sortOrder }, { it.id })
    val byId = points.associateBy { it.id }
    val orderedSubjects = subjects.sortedWith(bySortOrder({ it.sortOrder }, { it.id.toLong() }))

    fun treeFor(subject: Subject): SubjectTree {
        val owned = points.filter { it.subjectId == subject.id }
        val childrenOf = owned.groupBy { it.parentId }
        fun node(point: KnowledgePoint): KnowledgeNode =
            KnowledgeNode(
                point = point,
                children = childrenOf[point.id].orEmpty().sortedWith(pointSort).map(::node),
            )
        val roots = owned
            .filter { it.parentId == null || byId[it.parentId]?.subjectId != subject.id }
            .sortedWith(pointSort)
            .map(::node)
        return SubjectTree(subject = subject, roots = roots)
    }
    return orderedSubjects.map(::treeFor)
}

/**
 * 本地染色统计（断网可用，§9.3）：从本地 mistakes 的 kp_ids + mastery 统计
 * 每知识点错题数/未掌握数（mastery != MASTERED 计入未掌握）。
 * 服务端 GetTree 的染色是权威（WEAK 由 weakness_score 判定），本函数仅离线降级版。
 */
/** 归档错题不计入染色统计（与服务端一致）。 */
fun overlayStats(mistakes: List<Mistake>): Map<Long, KnowledgeOverlayStat> {
    val counts = mutableMapOf<Long, Pair<Int, Int>>() // kp_id → (错题数, 未掌握数)
    for (m in mistakes) {
        if (m.isArchived) continue
        val mastered = m.mastery == "MASTERED"
        for (kpId in m.kpIds) {
            val (total, unmastered) = counts[kpId] ?: (0 to 0)
            counts[kpId] = (total + 1) to (unmastered + if (mastered) 0 else 1)
        }
    }
    return counts.mapValues { (_, v) -> KnowledgeOverlayStat(mistakeCount = v.first, unmasteredCount = v.second) }
}
