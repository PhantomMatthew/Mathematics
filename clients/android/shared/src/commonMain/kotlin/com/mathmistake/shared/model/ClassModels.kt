package com.mathmistake.shared.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

// ========== 多教材版本（openapi.yaml /knowledge/curricula*，ARCHITECTURE.md §10.6）==========

/** 教材版本（也是 catalog 同步 entity_type=curriculum 的 payload，未知字段如 tenant_id 被忽略）。 */
@Serializable
data class CurriculumMetadata(
    val version: String = "",
    @SerialName("grade_min") val gradeMin: Int? = null,
    @SerialName("grade_max") val gradeMax: Int? = null,
    @SerialName("course_scope") val courseScope: String = "",
    @SerialName("review_status") val reviewStatus: String = "",
    @SerialName("based_on") val basedOn: String = "",
    @SerialName("reviewed_by") val reviewedBy: String = "",
    @SerialName("reviewed_at") val reviewedAt: String = "",
)

@Serializable
data class Curriculum(
    val id: Int,
    @SerialName("subject_id") val subjectId: Int = 0,
    val code: String = "",
    val name: String = "",
    val publisher: String = "",
    val stage: String = "",
    @SerialName("sort_order") val sortOrder: Int = 0,
    val deprecated: Boolean = false,
    val metadata: CurriculumMetadata? = null,
) {
    val gradeSpan: IntRange?
        get() {
            val min = metadata?.gradeMin
            val max = metadata?.gradeMax
            if (min != null && max != null && min >= 1 && max <= 12 && min <= max) return min..max
            return when (stage) {
                "primary" -> 1..6
                "junior" -> 7..9
                "senior" -> 10..12
                else -> null
            }
        }

    fun includesGrade(grade: Int?): Boolean =
        grade == null || grade !in 1..12 || gradeSpan?.contains(grade) != false

    val gradeLabel: String
        get() = gradeSpan?.let { "${it.first}–${it.last} 年级" } ?: "年级范围未知"

    val courseScopeLabel: String
        get() = when (metadata?.courseScope) {
            "core" -> "课程框架"
            "required" -> "必修"
            "elective" -> "选修"
            "mixed" -> "含选修"
            else -> "课程范围未注明"
        }

    val isDraft: Boolean
        get() = metadata?.reviewStatus == "draft" ||
            metadata?.version?.lowercase()?.contains("-draft") == true ||
            code.contains("-framework") ||
            listOf("框架", "待审核", "草案", "草稿").any { name.contains(it) }

    val reviewLabel: String
        get() = if (isDraft) "草案（待审核）" else if (metadata?.reviewStatus == "reviewed") "已审核" else "未审核"

    val metadataLabel: String
        get() = buildList {
            add(gradeLabel)
            add(courseScopeLabel)
            add(reviewLabel)
            add(metadata?.version?.takeIf { it.isNotBlank() }?.let { "版本 $it" } ?: "版本未注明")
            metadata?.basedOn?.takeIf { it.isNotBlank() }?.let { add("依据：$it") }
            metadata?.reviewedBy?.takeIf { it.isNotBlank() }?.let { add("审核标注：$it") }
            metadata?.reviewedAt?.takeIf { it.isNotBlank() }?.let { add("审核时间：$it") }
        }.joinToString(" · ")
}

@Serializable
data class CurriculumSelection(
    @SerialName("subject_id") val subjectId: Int,
    @SerialName("curriculum_id") val curriculumId: Int,
)

@Serializable
data class CurriculaResponse(
    val curricula: List<Curriculum> = emptyList(),
    val selections: List<CurriculumSelection> = emptyList(),
)

@Serializable
data class CurriculumSelectionsResponse(val selections: List<CurriculumSelection> = emptyList())

@Serializable
data class SetCurriculumSelectionRequest(
    @SerialName("subject_id") val subjectId: Int,
    /** 0 = 清除选择。 */
    @SerialName("curriculum_id") val curriculumId: Int,
)

/** catalog 同步 entity_type=kp_mapping 的 payload（每对只存一行，查询按对称处理）。 */
@Serializable
data class KpMapping(
    val id: Long,
    @SerialName("from_kp") val fromKp: Long = 0,
    @SerialName("to_kp") val toKp: Long = 0,
    val relation: String = "",
    val weight: Double = 0.0,
)

object MappingRelation {
    const val EQUIVALENT = "EQUIVALENT"
    const val PARTIAL = "PARTIAL"
}

@Serializable
data class KpMappingEntry(
    val kp: KnowledgePoint,
    val relation: String = "",
    val weight: Double = 0.0,
)

@Serializable
data class KpMappingsResponse(
    @SerialName("kp_id") val kpId: Long = 0,
    val mappings: List<KpMappingEntry> = emptyList(),
)

// ========== 班级 / 教师端（org-svc，在线 REST，不进 sync SSOT）==========

object OrgRole {
    const val ORG_ADMIN = "ORG_ADMIN"
    const val TEACHER = "TEACHER"
    const val STUDENT = "STUDENT"
}

@Serializable
data class Org(
    val id: String,
    val name: String = "",
    @SerialName("org_type") val orgType: String = "",
    @SerialName("my_role") val myRole: String = "",
    val archived: Boolean = false,
    @SerialName("created_at") val createdAt: String? = null,
)

@Serializable
data class SchoolClass(
    val id: String,
    @SerialName("org_id") val orgId: String = "",
    @SerialName("org_name") val orgName: String = "",
    val name: String = "",
    val grade: Int = 0,
    @SerialName("subject_id") val subjectId: Int = 0,
    @SerialName("allow_mistake_detail") val allowMistakeDetail: Boolean = false,
    val archived: Boolean = false,
    /** TEACHER / STUDENT；ORG_ADMIN 非班级成员时为空。 */
    @SerialName("my_role") val myRole: String = "",
    @SerialName("my_share_mistake_detail") val myShareMistakeDetail: Boolean = false,
    @SerialName("my_stats_consent_at") val myStatsConsentAt: String? = null,
    @SerialName("student_count") val studentCount: Int = 0,
    @SerialName("teacher_count") val teacherCount: Int = 0,
    @SerialName("created_at") val createdAt: String? = null,
)

@Serializable
data class ClassMember(
    @SerialName("user_id") val userId: String,
    val nickname: String = "",
    val grade: Int = 0,
    val role: String = "",
    @SerialName("stats_consent_at") val statsConsentAt: String? = null,
    @SerialName("share_mistake_detail") val shareMistakeDetail: Boolean = false,
    @SerialName("joined_at") val joinedAt: String? = null,
)

object InviteStatus {
    const val ACTIVE = "ACTIVE"
    const val EXPIRED = "EXPIRED"
    const val REVOKED = "REVOKED"
    const val EXHAUSTED = "EXHAUSTED"
}

@Serializable
data class Invite(
    val id: String,
    val code: String = "",
    val role: String = "",
    val status: String = "",
    @SerialName("max_uses") val maxUses: Int = 0,
    @SerialName("use_count") val useCount: Int = 0,
    @SerialName("expires_at") val expiresAt: String? = null,
)

@Serializable
data class InvitePreview(
    @SerialName("org_name") val orgName: String = "",
    @SerialName("class_name") val className: String = "",
    val role: String = "",
    @SerialName("teacher_nicknames") val teacherNicknames: List<String> = emptyList(),
    val status: String = "",
    @SerialName("requires_consent") val requiresConsent: Boolean = false,
    @SerialName("shared_with_teacher") val sharedWithTeacher: List<String> = emptyList(),
    @SerialName("already_member") val alreadyMember: Boolean = false,
)

@Serializable
data class JoinResult(
    @SerialName("org_id") val orgId: String = "",
    @SerialName("class_id") val classId: String? = null,
    val role: String = "",
)

@Serializable
data class ClassKpWeakness(
    @SerialName("kp_id") val kpId: Long = 0,
    @SerialName("kp_name") val kpName: String = "",
    @SerialName("students_affected") val studentsAffected: Int = 0,
    @SerialName("mistake_count") val mistakeCount: Int = 0,
    @SerialName("unmastered_count") val unmasteredCount: Int = 0,
    @SerialName("total_lapses") val totalLapses: Long = 0,
    @SerialName("weakness_score") val weaknessScore: Double = 0.0,
)

/** 班级聚合统计：恒聚合（aggregate_only），不含任何个人明细。 */
@Serializable
data class ClassStats(
    @SerialName("class_id") val classId: String = "",
    @SerialName("window_days") val windowDays: Int = 0,
    @SerialName("student_count") val studentCount: Int = 0,
    @SerialName("total_mistakes") val totalMistakes: Int = 0,
    @SerialName("unmastered_mistakes") val unmasteredMistakes: Int = 0,
    @SerialName("new_mistakes") val newMistakes: Int = 0,
    @SerialName("mastered_in_window") val masteredInWindow: Int = 0,
    @SerialName("reviews_done") val reviewsDone: Int = 0,
    @SerialName("students_reviewed") val studentsReviewed: Int = 0,
    @SerialName("review_participation_rate") val reviewParticipationRate: Double = 0.0,
    @SerialName("overdue_reviews") val overdueReviews: Int = 0,
    @SerialName("weak_kps") val weakKps: List<ClassKpWeakness> = emptyList(),
    @SerialName("aggregate_only") val aggregateOnly: Boolean = true,
    /** 在册学生数 < min_cohort：仅返回总量，weak_kps 为空。 */
    val suppressed: Boolean = false,
    @SerialName("min_cohort") val minCohort: Int = 0,
    /** 防差分：按日冻结快照时间（RFC3339）。 */
    @SerialName("snapshot_at") val snapshotAt: String? = null,
    /** 仅入班满该天数的成员计入。 */
    @SerialName("min_tenure_days") val minTenureDays: Int? = null,
    /** 人数是否已按 rounding_step 取整（近似值）。 */
    @SerialName("counts_rounded") val countsRounded: Boolean = false,
    @SerialName("rounding_step") val roundingStep: Int? = null,
)

@Serializable
data class AssignmentStudent(
    @SerialName("user_id") val userId: String = "",
    val nickname: String = "",
    /** ASSIGNED / FAILED（见 fail_code）。 */
    val status: String = "",
    /** NO_SOURCE_MISTAKES / QUOTA_EXCEEDED / PRACTICE_ERROR。 */
    @SerialName("fail_code") val failCode: String = "",
    @SerialName("practice_set_id") val practiceSetId: String = "",
    /** GENERATING / READY / IN_PROGRESS / FINISHED；匿名化后为空。 */
    @SerialName("practice_status") val practiceStatus: String = "",
    @SerialName("has_score") val hasScore: Boolean = false,
    val score: Double = 0.0,
    @SerialName("finished_at") val finishedAt: String? = null,
    @SerialName("answer_shared") val answerShared: Boolean = false,
)

@Serializable
data class AssignmentProgress(
    val total: Int = 0,
    val assigned: Int = 0,
    val failed: Int = 0,
    @SerialName("in_progress") val inProgress: Int = 0,
    val finished: Int = 0,
    @SerialName("avg_score") val avgScore: Double = 0.0,
    val scored: Int = 0,
)

@Serializable
data class Assignment(
    val id: String,
    @SerialName("class_id") val classId: String = "",
    @SerialName("class_name") val className: String = "",
    val title: String = "",
    @SerialName("kp_id") val kpId: Long = 0,
    @SerialName("kp_name") val kpName: String = "",
    @SerialName("per_mistake") val perMistake: Int = 0,
    @SerialName("time_limit_s") val timeLimitS: Int = 0,
    @SerialName("due_at") val dueAt: String? = null,
    @SerialName("created_at") val createdAt: String? = null,
    val progress: AssignmentProgress? = null,
    /** 教师已撤回：不再提醒/汇总，不可重新派发。 */
    val withdrawn: Boolean = false,
    /** 到期前提醒偏移（小时，教师视图；空 = 不提醒）。 */
    @SerialName("reminder_offsets_hours") val reminderOffsetsHours: List<Int>? = null,
    val students: List<AssignmentStudent> = emptyList(),
    val kind: String = "kp_variant",
    @SerialName("bank_paper_id") val bankPaperId: String = "",
    @SerialName("bank_paper_revision") val bankPaperRevision: Int = 0,
    @SerialName("bank_paper_title") val bankPaperTitle: String = "",
    @SerialName("answer_review_enabled") val answerReviewEnabled: Boolean = false,
    @SerialName("max_total") val maxTotal: Double = 0.0,
)

@Serializable
data class OrgList(val items: List<Org> = emptyList())

@Serializable
data class ClassList(val items: List<SchoolClass> = emptyList())

@Serializable
data class MemberList(val items: List<ClassMember> = emptyList())

@Serializable
data class InviteList(val items: List<Invite> = emptyList())

@Serializable
data class AssignmentList(val items: List<Assignment> = emptyList())

@Serializable
data class CreateOrgRequest(
    val name: String,
    @SerialName("org_type") val orgType: String = "SCHOOL",
)

@Serializable
data class CreateClassRequest(
    val name: String,
    val grade: Int? = null,
    @SerialName("subject_id") val subjectId: Int? = null,
)

@Serializable
data class CreateInviteRequest(
    val role: String = OrgRole.STUDENT,
    @SerialName("max_uses") val maxUses: Int? = null,
    @SerialName("expires_in_hours") val expiresInHours: Int? = null,
)

@Serializable
data class JoinInviteRequest(val code: String, val consent: Boolean = false)

@Serializable
data class ConsentRequest(@SerialName("share_mistake_detail") val shareMistakeDetail: Boolean)

@Serializable
data class CreateAssignmentRequest(
    val title: String,
    @SerialName("kp_id") val kpId: Long,
    @SerialName("per_mistake") val perMistake: Int? = null,
    @SerialName("time_limit_s") val timeLimitS: Int? = null,
    @SerialName("due_at") val dueAt: String? = null,
    /** null = 省略（服务端默认 [24]）；[] = 不提醒；仅可在设置 due_at 时提供。 */
    @SerialName("reminder_offsets_hours") val reminderOffsetsHours: List<Int>? = null,
    @SerialName("student_ids") val studentIds: List<String>? = null,
)
