package com.mathmistake.shared.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

/**
 * REST/同步协议数据模型，字段与 openapi.yaml / SYNC_PROTOCOL.md 对齐。
 * 传输 snake_case（@SerialName），端内驼峰（ARCHITECTURE.md §4.6）。
 * 两端 JSON 解码均为宽松模式（ignoreUnknownKeys），未知字段忽略（协议 §10）。
 */

// ========== auth / users ==========

@Serializable
data class TokenPair(
    @SerialName("access_token") val accessToken: String,
    @SerialName("access_token_ttl_s") val accessTokenTtlS: Long = 0,
    @SerialName("refresh_token") val refreshToken: String,
    @SerialName("refresh_token_ttl_s") val refreshTokenTtlS: Long = 0,
    val user: User? = null,
    /** 本地落库时间（ApiClient 保存时打戳，非协议字段）：启动登录态判定用。 */
    @SerialName("saved_at_epoch_s") val savedAtEpochSec: Long = 0,
) {
    /** access token 是否仍在有效期内（留 60s 余量；对齐 iOS AppEnvironment.live 的启动判定）。 */
    fun isAccessValid(nowEpochSec: Long): Boolean =
        savedAtEpochSec > 0 && accessTokenTtlS > 0 &&
            nowEpochSec < savedAtEpochSec + accessTokenTtlS - TOKEN_VALIDITY_SKEW_SEC
}

/** 启动登录态判定的有效期安全余量（秒）。 */
private const val TOKEN_VALIDITY_SKEW_SEC = 60L

@Serializable
data class User(
    val id: String,
    val phone: String = "",
    val nickname: String = "",
    val grade: Int = 0,
    /** 1 小时预签名 GET，会过期；显示失败时重新拉 /users/me。 */
    @SerialName("avatar_url") val avatarUrl: String = "",
    /** 头像对象 key（avatars/<uid>/<uuid>.<ext>）；空 = 无头像。 */
    @SerialName("avatar_key") val avatarKey: String = "",
    @SerialName("created_at") val createdAt: String = "",
)

@Serializable
data class LoginRequest(
    val phone: String,
    val code: String,
    @SerialName("device_id") val deviceId: String,
    /** 注销冷静期确认恢复（缺省 false；仅在用户确认后带 true 重试，验证码未消费可原样复用）。 */
    @SerialName("confirm_restore") val confirmRestore: Boolean = false,
)

@Serializable
data class RefreshRequest(
    @SerialName("refresh_token") val refreshToken: String,
)

// ========== mistakes ==========

/** 错题内容 JSONB（mistakes.content / generated_problems.content 同构）。 */
@Serializable
data class MistakeContent(
    @SerialName("stem_text") val stemText: String = "",
    @SerialName("stem_latex") val stemLatex: String = "",
    val images: List<String> = emptyList(),
    val options: List<ChoiceOption> = emptyList(),
    val answer: String = "",
    @SerialName("my_answer") val myAnswer: String = "",
    val analysis: String = "",
    @SerialName("note_images") val noteImages: List<String> = emptyList(),
    @SerialName("code_blocks") val codeBlocks: List<ProblemCodeBlock> = emptyList(),
    @SerialName("answer_type") val answerType: String = "",
    @SerialName("part_prompt_text") val partPromptText: String = "",
    @SerialName("part_prompt_latex") val partPromptLatex: String = "",
    val rubric: List<ProblemRubricItem> = emptyList(),
)

@Serializable
data class ProblemCodeBlock(
    val language: String = "",
    val source: String = "",
    val caption: String = "",
)

@Serializable
data class ProblemRubricItem(
    val point: String = "",
    val score: Double = 0.0,
)

@Serializable
data class ChoiceOption(
    val key: String,
    val text: String = "",
)

@Serializable
data class Mistake(
    val id: String, // 客户端生成 UUID v4（协议 §3.1）
    @SerialName("subject_id") val subjectId: Int = 0,
    val content: MistakeContent = MistakeContent(),
    val mastery: String = "UNMASTERED",
    @SerialName("ocr_status") val ocrStatus: String = "NONE",
    val source: String = "",
    val difficulty: Int = 0,
    @SerialName("tag_ids") val tagIds: List<String> = emptyList(),
    @SerialName("kp_ids") val kpIds: List<Long> = emptyList(),
    val provenance: JsonObject = JsonObject(emptyMap()),
    @SerialName("created_at") val createdAt: String = "",
    @SerialName("updated_at") val updatedAt: String = "",
    /** 归档时间（RFC3339）；null = 未归档。上行用 `archived` 布尔，缺省 = 不改（SYNC_PROTOCOL §7.1）。 */
    @SerialName("archived_at") val archivedAt: String? = null,
) {
    val isArchived: Boolean get() = !archivedAt.isNullOrBlank()
}

// ========== tags（user_data 域一等实体，mistake-svc）==========

/**
 * 标签（tags 表 payload；下行载荷为服务端 tags 整行：id/user_id/name/type/sort_order/created_at/updated_at）。
 * user_id = null 表示系统预置标签（服务端 tags.user_id NULL）：可引用打标，客户端不可改/删（UI 禁用）。
 * 上行 mutation payload 对齐后端 tagPayload：{name, type, sort_order}（type 空时服务端兜底 CUSTOM）。
 */
@Serializable
data class Tag(
    val id: String, // 客户端生成 UUID v4（协议 §3.1）
    @SerialName("user_id") val userId: String? = null,
    val name: String = "",
    val type: String = "CUSTOM", // 服务端表默认 CAUSE；上行空串时服务端兜底 CUSTOM，本地新建统一 CUSTOM
    @SerialName("sort_order") val sortOrder: Int = 0,
    /** 仅 GET /tags 返回；口径由服务端定，UI 展示以本地未归档计数为准。 */
    @SerialName("mistake_count") val mistakeCount: Int? = null,
    @SerialName("created_at") val createdAt: String = "",
    @SerialName("updated_at") val updatedAt: String = "",
) {
    /** 系统预置标签：可引用打标，不可改/删。本地新建未下行的标签 userId 置 ""（非 null），不误判为系统。 */
    val isSystem: Boolean get() = userId == null
}

// ========== review ==========

/** review_plans：服务端权威（协议 §6.1），客户端不推送 plan 参数。 */
@Serializable
data class ReviewPlan(
    val id: String,
    @SerialName("mistake_id") val mistakeId: String,
    @SerialName("next_review_at") val nextReviewAt: String = "",
    @SerialName("interval_days") val intervalDays: Double = 1.0,
    @SerialName("ease_factor") val easeFactor: Double = 2.5,
    @SerialName("review_count") val reviewCount: Int = 0,
    @SerialName("lapse_count") val lapseCount: Int = 0,
    @SerialName("consecutive_remembered") val consecutiveRemembered: Int = 0,
    /** 冗余自 mistakes（proto review.v1.ReviewPlan）；本地评分即时回写，下次 sync 以服务端为准。 */
    val mastery: String = "",
)

/** review_logs：上行 append-only（协议 §6.1），永不冲突。 */
@Serializable
data class ReviewLogRequest(
    @SerialName("plan_id") val planId: String,
    @SerialName("mistake_id") val mistakeId: String,
    val grade: String, // FORGOT | FUZZY | REMEMBERED
    @SerialName("duration_ms") val durationMs: Long = 0,
)

/**
 * review_logs 实体全量字段（id 客户端生成 UUID v4，协议 §3.1）：
 * 本地评分落库 + 上行 mutation payload 共用（字段对齐 proto SubmitReviewLogRequest）。
 */
@Serializable
data class ReviewLog(
    val id: String,
    @SerialName("plan_id") val planId: String,
    @SerialName("mistake_id") val mistakeId: String,
    val grade: String, // FORGOT | FUZZY | REMEMBERED
    @SerialName("duration_ms") val durationMs: Long = 0,
    @SerialName("reviewed_at") val reviewedAt: String = "",
)

@Serializable
data class TodayQueue(
    val items: List<TodayItem> = emptyList(),
    @SerialName("new_quota") val newQuota: Int = 0,
)

@Serializable
data class TodayItem(
    val plan: ReviewPlan,
    val mistake: Mistake? = null,
)

// ========== uploads / OCR 确认 ==========

/** POST /uploads/sts 请求体（openapi.yaml）：purpose=mistake_image|note_image|avatar，file_ext=jpg|png|heic|webp。 */
@Serializable
data class StsRequest(
    val purpose: String,
    @SerialName("file_ext") val fileExt: String,
)

/**
 * POST /uploads/sts 响应：对象存储直传凭证（按用户隔离路径 {user_id}/{yyyy-mm}/{uuid}，15 分钟有效）。
 * credential 为厂商相关结构，本项目网关统一产出预签名 PUT（method+url）。
 */
@Serializable
data class StsResponse(
    val endpoint: String = "",
    val bucket: String = "",
    @SerialName("object_key") val objectKey: String = "",
    val credential: StsCredential = StsCredential(),
    @SerialName("expires_at") val expiresAt: String = "",
    /** purpose=avatar 时返回的体积上限（1048576）。 */
    @SerialName("max_bytes") val maxBytes: Long? = null,
    /** 直传时必须使用的 Content-Type。 */
    @SerialName("content_type") val contentType: String? = null,
)

@Serializable
data class StsCredential(
    val method: String = "PUT",
    val url: String = "",
)

/** POST /mistakes/{id}/confirm-ocr 请求体（openapi.yaml）：accepted=false 表示放弃本次识别结果。 */
@Serializable
data class ConfirmOcrRequest(
    val content: MistakeContent,
    @SerialName("kp_ids") val kpIds: List<Long> = emptyList(),
    val accepted: Boolean = true,
)

// ========== practice（在线 REST，openapi.yaml /practice/*，协议 §7）==========

/** 套卷状态机：GENERATING→READY→IN_PROGRESS→FINISHED。 */
object PracticeSetStatus {
    const val GENERATING = "GENERATING"
    const val READY = "READY"
    const val IN_PROGRESS = "IN_PROGRESS"
    const val FINISHED = "FINISHED"
    const val FAILED = "FAILED"
}

/** 套卷来源：MANUAL 手选错题 / KP 按知识点 / SMART 智能组卷。 */
object PracticeSource {
    const val MANUAL = "MANUAL"
    const val KP = "KP"
    const val SMART = "SMART"
    const val BANK = "BANK"
}

@Serializable
data class PracticeSet(
    val id: String,
    val title: String = "",
    val source: String = "", // MANUAL | KP | SMART
    @SerialName("subject_id") val subjectId: Int = 0,
    val status: String = "", // GENERATING | READY | IN_PROGRESS | FINISHED
    @SerialName("total_count") val totalCount: Int = 0,
    /** 计时模式秒数，null = 不限时。 */
    @SerialName("time_limit_s") val timeLimitS: Int? = null,
    val score: Double? = null,
    @SerialName("created_at") val createdAt: String = "",
    @SerialName("finished_at") val finishedAt: String? = null,
)

/** 答题视图题目（READY/IN_PROGRESS 下不含答案/解析，openapi.yaml 安全要点）。 */
@Serializable
data class PracticeProblemView(
    val id: String = "",
    @SerialName("stem_text") val stemText: String = "",
    @SerialName("stem_latex") val stemLatex: String = "",
    val images: List<String> = emptyList(),
    val options: List<ChoiceOption> = emptyList(),
    @SerialName("code_blocks") val codeBlocks: List<ProblemCodeBlock> = emptyList(),
    @SerialName("answer_type") val answerType: String = "",
    @SerialName("part_prompt_text") val partPromptText: String = "",
    @SerialName("part_prompt_latex") val partPromptLatex: String = "",
)

@Serializable
data class PracticeItemView(
    @SerialName("item_id") val itemId: String,
    val seq: Int = 0,
    val problem: PracticeProblemView = PracticeProblemView(),
    @SerialName("part_label") val partLabel: String = "",
    @SerialName("max_score") val maxScore: Double = 0.0,
    @SerialName("group_seq") val groupSeq: Int = 0,
    @SerialName("bank_content_id") val bankContentId: String = "",
)

/** generated_problems 实体：判分后（FINISHED）经成绩单下发，content 含完整解答。 */
@Serializable
data class GeneratedProblem(
    val id: String = "",
    @SerialName("mistake_id") val mistakeId: String = "",
    val content: MistakeContent = MistakeContent(),
    @SerialName("confidence_score") val confidenceScore: Double = 0.0,
    @SerialName("verify_method") val verifyMethod: String = "", // CROSS_MODEL | NONE
    @SerialName("ai_generated") val aiGenerated: Boolean = false,
    @SerialName("created_at") val createdAt: String = "",
)

@Serializable
data class PracticeResultItem(
    @SerialName("item_id") val itemId: String,
    val seq: Int = 0,
    val problem: GeneratedProblem = GeneratedProblem(),
    @SerialName("user_answer") val userAnswer: String = "",
    /** null = 主观题 LLM 判分中（openapi.yaml PracticeResultItem）。 */
    @SerialName("is_correct") val isCorrect: Boolean? = null,
    @SerialName("graded_by") val gradedBy: String = "", // AUTO | LLM
    @SerialName("grading_comment") val gradingComment: String = "",
    @SerialName("duration_ms") val durationMs: Long = 0,
    /** 源头错题（错因对比用）。 */
    @SerialName("source_mistake_id") val sourceMistakeId: String = "",
    /** 得分率 0..1；缺省 = 待判分或旧服务端（回退 is_correct）。 */
    @SerialName("score_ratio") val scoreRatio: Double? = null,
    /** 过程分得分点（仅 FINISHED 套卷的部分得分题返回）。 */
    val rubric: List<RubricPoint> = emptyList(),
    @SerialName("part_label") val partLabel: String = "",
    @SerialName("max_score") val maxScore: Double = 0.0,
    val provisional: Boolean = false,
    val review: AttemptReview? = null,
    @SerialName("attempt_id") val attemptId: String = "",
) {
    val effectiveScoreRatio: Double? get() = review?.scoreRatio ?: scoreRatio

    fun visibleGradingComment(finished: Boolean): String? =
        gradingComment.takeIf { finished && isCorrect != null && it.isNotBlank() }
}

/** 部分得分的得分点明细。 */
@Serializable
data class RubricPoint(
    val point: String = "",
    val awarded: Boolean = false,
    val reason: String = "",
)

/** POST /practice/problems/{id}/report 请求体（204 空响应）。 */
@Serializable
data class PracticeProblemReport(
    val reason: String = "",
    val categories: List<String> = listOf("OTHER"),
)

object PracticeReportCategory {
    val all = listOf("WRONG_ANSWER", "BAD_STEM", "DUPLICATE", "OTHER")
}

/** POST /practice/sets 请求体：MANUAL 必填 mistake_ids，KP 必填 kp_id。 */
@Serializable
data class CreatePracticeSetRequest(
    val source: String, // MANUAL | KP | SMART | BANK
    @SerialName("mistake_ids") val mistakeIds: List<String>? = null,
    @SerialName("kp_id") val kpId: Long? = null,
    @SerialName("per_mistake") val perMistake: Int = 2, // 每道错题生成几道变式，1-5
    @SerialName("time_limit_s") val timeLimitS: Int? = null,
    @SerialName("bank_paper_id") val bankPaperId: String? = null,
    @SerialName("bank_paper_revision") val bankPaperRevision: Int? = null,
    @SerialName("bank_problems") val bankProblems: List<BankProblemRef>? = null,
    @SerialName("bank_request_id") val bankRequestId: String? = null,
)

@Serializable
data class BankProblemRef(
    @SerialName("content_id") val contentId: String,
    val revision: Int,
)

/** POST /practice/sets 202 受理响应：异步生成，轮询 GET /practice/sets/{id}。 */
@Serializable
data class CreatePracticeSetResponse(
    @SerialName("set_id") val setId: String,
    val status: String = PracticeSetStatus.GENERATING,
)

/** GET /practice/sets 分页包络（openapi.yaml CursorPage + items）。 */
@Serializable
data class PracticeSetPage(
    val items: List<PracticeSet> = emptyList(),
    @SerialName("next_cursor") val nextCursor: String? = null,
    @SerialName("has_more") val hasMore: Boolean = false,
)

/** GET /practice/sets/{id} 答题视图。 */
@Serializable
data class PracticeSetDetail(
    val set: PracticeSet,
    val items: List<PracticeItemView> = emptyList(),
)

/**
 * POST /practice/sets/{id}/answers 的单题作答。
 * attempt_id：客户端生成的 UUID 幂等锚点，草稿存续期间稳定，
 * 提交重试复用同一 id，服务端按它去重（不重复判分）。
 */
@Serializable
data class PracticeAnswer(
    @SerialName("item_id") val itemId: String,
    @SerialName("user_answer") val userAnswer: String,
    @SerialName("duration_ms") val durationMs: Long? = null,
    @SerialName("attempt_id") val attemptId: String? = null,
)

@Serializable
data class SubmitAnswersRequest(
    val answers: List<PracticeAnswer>,
)

/** 交卷响应：客观题即时判分，主观题进 LLM 判分队列（结果经 sync 下行）。 */
@Serializable
data class SubmitAnswersResponse(
    @SerialName("graded_auto") val gradedAuto: Int = 0,
    @SerialName("pending_llm") val pendingLlm: Int = 0,
    @SerialName("preliminary_score") val preliminaryScore: Double = 0.0,
)

/** GET /practice/sets/{id}/result 成绩单。 */
@Serializable
data class PracticeSetResult(
    val set: PracticeSet,
    val items: List<PracticeResultItem> = emptyList(),
    /** 已判分作答得分率之和；无已判分作答时缺省。 */
    val earned: Double? = null,
    /** 已判分作答数。 */
    val total: Int? = null,
    /** 全卷加权满分。 */
    @SerialName("max_total") val maxTotal: Double? = null,
)

// ========== catalog（仅下行，全局版本号游标，协议 §5.3）==========

/** 学科（subjects 表 payload）。 */
@Serializable
data class Subject(
    val id: Int,
    val name: String = "",
    @SerialName("sort_order") val sortOrder: Int? = null,
)

/** 知识点（knowledge_points 表 payload，openapi.yaml KnowledgePoint）：level 1章/2节/3知识点。 */
@Serializable
data class KnowledgePoint(
    val id: Long,
    /** 编码，如 math.junior.9.2.1（SEED_FORMAT.md §5）。 */
    val code: String? = null,
    @SerialName("subject_id") val subjectId: Int? = null,
    @SerialName("parent_id") val parentId: Long? = null,
    val name: String = "",
    val level: Int? = null,
    /** 适用年级区间，如 [9, 9]。 */
    @SerialName("grade_range") val gradeRange: List<Int>? = null,
    @SerialName("sort_order") val sortOrder: Int? = null,
    /** 所属教材版本；旧数据可能缺省（缺省时不参与教材筛选）。 */
    @SerialName("curriculum_id") val curriculumId: Int? = null,
)

/** 知识点关联边（knowledge_edges 表 payload）：type = PREREQUISITE / RELATED / EXTENDS。 */
@Serializable
data class KnowledgeEdge(
    val id: Long,
    @SerialName("from_kp") val fromKp: Long? = null,
    @SerialName("to_kp") val toKp: Long? = null,
    val type: String? = null,
    val weight: Double? = null,
)

// ========== knowledge detail（在线权威详情/脉络/诊断）==========

@Serializable
data class KnowledgePointStats(
    @SerialName("mistake_count") val mistakeCount: Int = 0,
    @SerialName("unmastered_count") val unmasteredCount: Int = 0,
    val status: String = "UNTOUCHED",
)

@Serializable
data class KnowledgePointDetail(
    val kp: KnowledgePoint,
    val summary: String = "",
    val formulas: List<String> = emptyList(),
    val examples: List<String> = emptyList(),
    val prereqs: List<KnowledgePoint> = emptyList(),
    val successors: List<KnowledgePoint> = emptyList(),
    @SerialName("my_stats") val myStats: KnowledgePointStats = KnowledgePointStats(),
)

@Serializable
data class LineageNode(
    val kp: KnowledgePoint,
    val depth: Int = 0,
    @SerialName("edge_type") val edgeType: String = "",
    @SerialName("my_status") val myStatus: String = "UNTOUCHED",
)

@Serializable
data class KnowledgeLineage(
    @SerialName("root_id") val rootId: Long,
    @SerialName("prereq_chain") val prereqChain: List<LineageNode> = emptyList(),
    val successors: List<LineageNode> = emptyList(),
)

@Serializable
data class WeakPrereq(
    val kp: KnowledgePoint,
    val depth: Int = 0,
    @SerialName("unmastered_count") val unmasteredCount: Int = 0,
    @SerialName("total_lapses") val totalLapses: Int = 0,
)

@Serializable
data class KnowledgeDiagnosis(
    @SerialName("kp_id") val kpId: Long,
    @SerialName("weak_prereqs") val weakPrereqs: List<WeakPrereq> = emptyList(),
    val advice: String = "",
)

// ========== stats（在线 REST，openapi.yaml stats 域）==========

@Serializable
data class StatsOverview(
    @SerialName("total_mistakes") val totalMistakes: Int = 0,
    @SerialName("mastered_count") val masteredCount: Int = 0,
    @SerialName("mastery_rate") val masteryRate: Double = 0.0,
    @SerialName("streak_days") val streakDays: Int = 0,
    @SerialName("week_new_count") val weekNewCount: Int = 0,
    @SerialName("week_review_count") val weekReviewCount: Int = 0,
)

@Serializable
data class WeaknessItem(
    val kp: KnowledgePoint,
    @SerialName("mistake_count") val mistakeCount: Int = 0,
    @SerialName("unmastered_count") val unmasteredCount: Int = 0,
    @SerialName("total_lapses") val totalLapses: Int = 0,
    @SerialName("weakness_score") val weaknessScore: Double = 0.0,
)

@Serializable
data class WeaknessResponse(val items: List<WeaknessItem> = emptyList())

@Serializable
data class TrendPoint(
    val date: String,
    @SerialName("new_mistakes") val newMistakes: Int = 0,
    val reviewed: Int = 0,
    val mastered: Int = 0,
)

@Serializable
data class TrendResponse(val points: List<TrendPoint> = emptyList())

object StatsRange {
    const val WEEK = "week"
    const val MONTH = "month"
    const val QUARTER = "quarter"
}

data class StatsSnapshot(
    val overview: StatsOverview,
    val weakness: List<WeaknessItem> = emptyList(),
    val trend: List<TrendPoint> = emptyList(),
)

// ========== export（在线 REST，openapi.yaml export 域）==========

object ExportType {
    const val WORKBOOK = "WORKBOOK" // 错题本（含解答）
    const val RETEST_PAPER = "RETEST_PAPER" // 再测试卷（无答案，附答题区）
}

/** 导出任务状态机：PENDING→RENDERING→DONE / FAILED。 */
object ExportStatus {
    const val PENDING = "PENDING"
    const val RENDERING = "RENDERING"
    const val DONE = "DONE"
    const val FAILED = "FAILED"
}

/** POST /exports 的筛选条件（全可选；date_from/date_to 为 date 字符串）。 */
@Serializable
data class ExportFilters(
    @SerialName("subject_id") val subjectId: Int? = null,
    @SerialName("kp_ids") val kpIds: List<Long>? = null,
    val mastery: List<String>? = null,
    @SerialName("date_from") val dateFrom: String? = null,
    @SerialName("date_to") val dateTo: String? = null,
)

@Serializable
data class ExportOptions(
    @SerialName("include_answers") val includeAnswers: Boolean = false,
    val shuffle: Boolean = true,
)

/** POST /exports 请求体。 */
@Serializable
data class CreateExportRequest(
    val type: String, // WORKBOOK | RETEST_PAPER
    val filters: ExportFilters? = null,
    val options: ExportOptions? = null,
)

/** POST /exports 202 受理响应：异步渲染，轮询 GET /exports/{id}。 */
@Serializable
data class CreateExportResponse(
    @SerialName("export_id") val exportId: String,
    val status: String = ExportStatus.PENDING,
)

/**
 * 导出任务（openapi.yaml ExportJob）：
 * download_url 为对象存储预签名 GET（1 小时有效，免 Bearer——query 自带 X-Amz-Signature，
 * 双鉴权会被 S3 拒）；local dev 模式可能是服务器本地路径（非 http）。
 */
@Serializable
data class ExportJob(
    val id: String,
    val type: String = "",
    val status: String = "",
    @SerialName("download_url") val downloadUrl: String? = null,
    @SerialName("page_count") val pageCount: Int? = null,
    @SerialName("created_at") val createdAt: String = "",
)

/** GET /exports 分页包络（openapi.yaml CursorPage + items）。 */
@Serializable
data class ExportJobPage(
    val items: List<ExportJob> = emptyList(),
    @SerialName("next_cursor") val nextCursor: String? = null,
    @SerialName("has_more") val hasMore: Boolean = false,
)

object PushPlatform {
    const val IOS = "ios"
    const val ANDROID = "android"
    const val MACOS = "macos"
    const val WINDOWS = "windows"
    val all = listOf(IOS, ANDROID, MACOS, WINDOWS)
}

@Serializable
data class PushTokenRequest(
    @SerialName("device_id") val deviceId: String,
    val platform: String,
    val token: String,
)

// ========== 通用错误体 ==========

@Serializable
data class ApiError(
    val code: String = "",
    val message: String = "",
    @SerialName("request_id") val requestId: String = "",
    @SerialName("min_available_seq") val minAvailableSeq: Long? = null,
    /** 仅 409 REJOIN_COOLDOWN：距可重新入班的剩余秒数。 */
    @SerialName("retry_after_s") val retryAfterS: Long? = null,
)
