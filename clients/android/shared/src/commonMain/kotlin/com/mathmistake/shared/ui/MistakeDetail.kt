package com.mathmistake.shared.ui

import com.mathmistake.shared.knowledge.KnowledgeNode
import com.mathmistake.shared.knowledge.SubjectTree

/**
 * 错题详情展示数据组装（纯函数，便于单测；语义对齐 iOS MistakeDetailViewModel）：
 * kp_ids → 名称映射用本地 catalog 树（knowledgeForest，断网可用，§9.3），
 * 掌握度/难度 → 中文展示标签。
 */

/** SubjectTree 森林 → kp_id 名称平铺映射（对齐 iOS kpNameMap；未命中的 id 由 UI 回退「知识点 N」）。 */
fun kpNameMap(forest: List<SubjectTree>): Map<Long, String> {
    val map = mutableMapOf<Long, String>()
    fun walk(node: KnowledgeNode) {
        map[node.point.id] = node.point.name
        node.children.forEach(::walk)
    }
    forest.forEach { tree -> tree.roots.forEach(::walk) }
    return map
}

/** 掌握度 → 中文标签（UNMASTERED/REVIEWING/MASTERED；未知值原样展示，宽松兜底，§10）。 */
fun masteryLabel(mastery: String): String = when (mastery) {
    "UNMASTERED" -> "未掌握"
    "REVIEWING" -> "复习中"
    "MASTERED" -> "已掌握"
    else -> mastery.ifBlank { "—" }
}

/** 难度 → ★ 展示（1-5；0 = 未设置）。 */
fun difficultyLabel(difficulty: Int): String =
    if (difficulty in 1..5) "★".repeat(difficulty) else "未设置"
