package com.mathmistake.shared.ui

import com.mathmistake.shared.model.Assignment
import com.mathmistake.shared.model.AssignmentStudent
import com.mathmistake.shared.model.InvitePreview
import com.mathmistake.shared.model.InviteStatus
import com.mathmistake.shared.model.Org
import com.mathmistake.shared.model.OrgRole
import com.mathmistake.shared.model.SchoolClass
import com.mathmistake.shared.net.ApiHttpException

/** 班级/教师端纯逻辑（无 UI 依赖，便于单测）。 */

private const val INVITE_CODE_LENGTH = 8

/** 邀请码规整：去空白并转大写；非 8 位大写字母/数字返回 null（不发请求，也避免路径注入）。 */
fun normalizeInviteCode(input: String): String? {
    val code = input.filterNot { it.isWhitespace() }.uppercase()
    return code.takeIf { it.length == INVITE_CODE_LENGTH && it.all { c -> c in 'A'..'Z' || c in '0'..'9' } }
}

/** 加入按钮可用条件：邀请码有效、尚未入班，且需要同意时已勾选。 */
fun canJoin(preview: InvitePreview?, consent: Boolean): Boolean =
    preview != null &&
        preview.status == InviteStatus.ACTIVE &&
        !preview.alreadyMember &&
        (!preview.requiresConsent || consent)

/** 教师视角：任一班级为教师，或任一组织为管理员/教师。 */
fun isTeacherView(orgs: List<Org>, classes: List<SchoolClass>): Boolean =
    classes.any { it.myRole == OrgRole.TEACHER } ||
        orgs.any { it.myRole == OrgRole.ORG_ADMIN || it.myRole == OrgRole.TEACHER }

/** 可管理（邀请/成员/统计/作业）的班级：本人是班级教师，或所属组织的管理员。 */
fun manageableClasses(orgs: List<Org>, classes: List<SchoolClass>): List<SchoolClass> {
    val adminOrgs = orgs.filter { it.myRole == OrgRole.ORG_ADMIN }.map { it.id }.toSet()
    return classes.filter { it.myRole == OrgRole.TEACHER || it.orgId in adminOrgs }
}

/** 可建班的组织：管理员或教师。 */
fun orgsForClassCreation(orgs: List<Org>): List<Org> =
    orgs.filter { it.myRole == OrgRole.ORG_ADMIN || it.myRole == OrgRole.TEACHER }

private val ORG_ERROR_MESSAGES = mapOf(
    "CONSENT_REQUIRED" to "加入班级需先勾选同意向老师共享学习统计",
    "INVITE_EXPIRED" to "邀请码已过期，请向老师索取新的邀请码",
    "INVITE_REVOKED" to "邀请码已被老师撤销",
    "INVITE_EXHAUSTED" to "邀请码使用次数已用完",
    "INVITE_NOT_FOUND" to "邀请码不存在，请检查后重试",
    "ALREADY_MEMBER" to "你已经在该班级或机构中了",
    "CLASS_ARCHIVED" to "该班级已归档，无法加入或布置作业",
    "CLASS_FULL" to "班级人数已满",
    "CLASS_LIMIT" to "班级数量已达上限",
    "ORG_LIMIT" to "机构数量已达上限",
    "LAST_ADMIN" to "机构至少需要保留一位管理员",
    "NO_STUDENTS" to "班级里还没有学生，无法布置作业",
    "MISTAKE_DETAIL_DISABLED" to "该班级未开启错题明细查看",
    "MISTAKE_DETAIL_NOT_CONSENTED" to "该学生未同意开放错题明细",
    "ORG_ARCHIVED" to "该机构已归档，为只读状态，无法创建班级、邀请码或改名",
    "FORBIDDEN" to "没有权限执行此操作",
    "PERMISSION_DENIED" to "没有权限执行此操作",
    "NOT_FOUND" to "内容不存在或无权访问",
    "UNAVAILABLE" to "班级服务暂不可用，请稍后再试",
    "QUOTA_EXCEEDED" to "今日出题额度已用完",
    "ASSIGNMENT_WITHDRAWN" to "该作业已被老师撤回，无法继续此操作",
    "ASSIGNMENT_EXPIRED" to "作业已过期超过 7 天，无法催交",
    "INVALID_NOTIFICATION_CATEGORY" to "通知类别无效",
    "INVALID_CATEGORY_VALUE" to "通知类别的值无效",
    "INVALID_QUIET_TIME" to "免打扰时间格式应为 HH:MM",
    "INVALID_QUIET_HOURS" to "免打扰需同时设置开始、结束时间和时区，且开始与结束不能相同",
    "INVALID_TIMEZONE" to "时区无效，请选择有效的 IANA 时区（如 Asia/Shanghai）",
)

/** 后端错误码 → 友好中文；未知码返回 null（调用方回退原始 message）。 */
fun friendlyOrgErrorMessage(code: String): String? = ORG_ERROR_MESSAGES[code]

/** 异常 → 友好中文（仅 ApiHttpException 且错误码已知时有值）。 */
fun friendlyApiError(e: Throwable): String? = (e as? ApiHttpException)?.let {
    when (it.code) {
        "REJOIN_COOLDOWN" -> rejoinCooldownMessage(it.retryAfterS)
        "NUDGE_TOO_SOON" -> nudgeTooSoonMessage(it.retryAfterS)
        else -> friendlyOrgErrorMessage(it.code) ?: friendlyTagErrorMessage(it.code)
    }
}

/** 催交限流：按 retry_after_s 向上取整为小时；缺省给通用提示。 */
fun nudgeTooSoonMessage(retryAfterS: Long?): String {
    if (retryAfterS == null || retryAfterS <= 0) return "刚刚催交过，请稍后再试"
    val hours = (retryAfterS + 3_599) / 3_600
    return "${hours}小时后可再次催交"
}

/** 催交结果提示：notified=0 表示没有未完成的学生。 */
fun nudgeResultMessage(notified: Int): String =
    if (notified <= 0) "没有未完成的学生，无需催交" else "已提醒 $notified 位未完成的学生"


private const val SECONDS_PER_DAY = 86_400L

/** 退出班级后的重新加入冷却：按 retry_after_s 向上取整为天；缺省给通用提示。 */
fun rejoinCooldownMessage(retryAfterS: Long?): String {
    if (retryAfterS == null || retryAfterS <= 0) return "退出后需等待一段时间才能重新加入"
    val days = (retryAfterS + SECONDS_PER_DAY - 1) / SECONDS_PER_DAY
    return "退出后需等待约 $days 天才能重新加入"
}

/** 教材版本设置失败（PUT /knowledge/curricula/selection）按状态码给出提示。 */
fun curriculumErrorMessage(e: Throwable): String? = (e as? ApiHttpException)?.let {
    when (it.status) {
        404 -> "教材版本不存在"
        400 -> "该教材版本不属于此学科"
        409 -> "该教材版本已弃用，无法选择"
        else -> null
    }
}

/** 作业逐生状态文案：派发失败给原因；已出分显示分数。 */
fun assignmentStudentLabel(s: AssignmentStudent): String = when {
    s.status == "FAILED" -> "派发失败：" + when (s.failCode) {
        "NO_SOURCE_MISTAKES" -> "该学生在此知识点暂无错题"
        "QUOTA_EXCEEDED" -> "出题额度不足"
        "PRACTICE_ERROR" -> "练习集创建出错"
        else -> s.failCode.ifBlank { "未知原因" }
    }
    s.hasScore -> "已完成 · ${formatScore(s.score)} 分"
    else -> when (s.practiceStatus) {
        "GENERATING" -> "题目生成中"
        "READY" -> "待作答"
        "IN_PROGRESS" -> "作答中"
        "FINISHED" -> "已交卷（判分中）"
        else -> "已布置"
    }
}

fun formatScore(score: Double): String {
    val tenths = kotlin.math.round(score * 10).toLong()
    return if (tenths % 10 == 0L) (tenths / 10).toString() else "${tenths / 10}.${kotlin.math.abs(tenths % 10)}"
}

fun formatPercent(rate: Double): String = "${kotlin.math.round(rate * 100).toLong()}%"

/** 存在可重新派发的学生（派发失败且非「无错题」类不可恢复之外的均允许重试，由服务端裁决）。 */
fun hasRedispatchable(a: Assignment): Boolean = (a.progress?.failed ?: a.students.count { it.status == "FAILED" }) > 0

/** 我的作业：本人那一行（学生视角 students 仅含本人）。 */
fun myRow(a: Assignment): AssignmentStudent? = a.students.firstOrNull()

/** 我的作业是否可进入练习：已派发且有练习集。 */
fun canOpenAssignment(a: Assignment): Boolean {
    val row = myRow(a) ?: return false
    return !a.withdrawn && row.status != "FAILED" && row.practiceSetId.isNotBlank()
}

/** 学生端不展示已撤回作业（含其提醒入口）。 */
fun visibleMyAssignments(list: List<Assignment>): List<Assignment> = list.filterNot { it.withdrawn }

/** 可选正整数输入：空 = 不设（Optional(null)）；非法/越界返回 null（调用方提示）。 */
class OptionalInt(val value: Int?)

fun parseOptionalPositive(text: String, max: Int = Int.MAX_VALUE): OptionalInt? {
    val t = text.trim()
    if (t.isEmpty()) return OptionalInt(null)
    val n = t.toIntOrNull() ?: return null
    return if (n in 1..max) OptionalInt(n) else null
}

/** 教材对应关系文案：「教材名 · 知识点名（等价/部分对应，匹配度 N%）」。 */
fun mappingLabel(entry: com.mathmistake.shared.model.KpMappingEntry, curriculumName: String?): String {
    val relation = when (entry.relation) {
        com.mathmistake.shared.model.MappingRelation.EQUIVALENT -> "等价"
        com.mathmistake.shared.model.MappingRelation.PARTIAL -> "部分对应"
        else -> "相关"
    }
    val head = curriculumName?.let { "$it · " }.orEmpty()
    return "$head${entry.kp.name}（$relation，匹配度 ${formatPercent(entry.weight)}）"
}

/** 统计被最小群体规则隐藏时的提示；未隐藏返回 null。 */
fun statsSuppressedNotice(stats: com.mathmistake.shared.model.ClassStats): String? =
    if (!stats.suppressed) null
    else "班级参与同学不足 ${stats.minCohort.takeIf { it > 0 } ?: 5} 人，为保护隐私仅显示总量"

/** 防差分提示：快照时间、仅统计入班满 N 天、人数为近似值；无任何防差分字段返回 null。 */
fun statsSnapshotNotice(stats: com.mathmistake.shared.model.ClassStats): String? {
    val parts = buildList {
        stats.snapshotAt?.takeIf { it.isNotBlank() }?.let { add("数据截至 ${formatSnapshotTime(it)}") }
        stats.minTenureDays?.takeIf { it > 0 }?.let { add("仅统计入班满 $it 天的成员") }
        if (stats.countsRounded) {
            add(stats.roundingStep?.takeIf { it > 1 }?.let { "人数为近似值（按 $it 取整）" } ?: "人数为近似值")
        }
    }
    return parts.takeIf { it.isNotEmpty() }?.joinToString("；")
}

/** RFC3339 → "yyyy-MM-dd HH:mm"（按字面截取，不做时区换算）；格式异常原样返回。 */
fun formatSnapshotTime(rfc3339: String): String =
    if (rfc3339.length >= 16 && rfc3339[10] == 'T') rfc3339.substring(0, 10) + " " + rfc3339.substring(11, 16) else rfc3339
