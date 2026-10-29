package com.mathmistake.shared.ui

/**
 * 作业推送路由（FCM data 键均为字符串）。
 * - assignment.assigned / assignment.due_soon（学生）：/practice/sets/<practice_set_id>
 * - assignment.nudge（学生，预留）：同学生作业路由
 * - assignment.due_summary（教师）：/classes/<class_id>/assignments/<assignment_id>
 */
sealed interface PushRoute {
    data class PracticeSet(val setId: String) : PushRoute
    data class ClassAssignment(val classId: String, val assignmentId: String) : PushRoute
    data class ClassHome(val classId: String) : PushRoute
    data object Home : PushRoute
}

private val ID_PATTERN = Regex("^[A-Za-z0-9_-]{1,64}$")
private val ASSIGNMENT_TYPES = setOf("assignment.assigned", "assignment.due_soon", "assignment.due_summary", "assignment.nudge")

/**
 * 解析推送 data → 路由；非作业类推送返回 null（不处理）。
 * 优先按 type + 显式键取 id（防 route 被篡改），route 仅作兜底；id 非法即安全降级：
 * 能定位班级 → 班级页，否则首页。
 */
fun parsePushRoute(data: Map<String, String>): PushRoute? {
    val type = data["type"] ?: return null
    if (type !in ASSIGNMENT_TYPES) return null
    val route = data["route"].orEmpty()
    val parts = route.split('/').filter { it.isNotEmpty() }
    val classId = data["class_id"].validId() ?: parts.getOrNull(1)?.takeIf { parts.firstOrNull() == "classes" }.validId()
    return when (type) {
        "assignment.due_summary" -> {
            val assignmentId = data["assignment_id"].validId()
                ?: parts.getOrNull(3)?.takeIf { parts.getOrNull(2) == "assignments" }.validId()
            when {
                classId != null && assignmentId != null -> PushRoute.ClassAssignment(classId, assignmentId)
                classId != null -> PushRoute.ClassHome(classId)
                else -> PushRoute.Home
            }
        }
        else -> {
            val setId = data["practice_set_id"].validId()
                ?: parts.getOrNull(2)?.takeIf { parts.firstOrNull() == "practice" && parts.getOrNull(1) == "sets" }.validId()
            when {
                setId != null -> PushRoute.PracticeSet(setId)
                classId != null -> PushRoute.ClassHome(classId)
                else -> PushRoute.Home
            }
        }
    }
}

private fun String?.validId(): String? = this?.takeIf { ID_PATTERN.matches(it) }
