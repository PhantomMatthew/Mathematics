package com.mathmistake.shared.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

@Serializable
data class CompetitionLevel(
    val code: String = "",
    val name: String = "",
    @SerialName("sort_order") val sortOrder: Int = 0,
    val stages: List<String> = emptyList(),
)

@Serializable
data class CompetitionTrack(
    val id: Int,
    @SerialName("subject_id") val subjectId: Int = 0,
    val code: String = "",
    val name: String = "",
    val levels: List<CompetitionLevel> = emptyList(),
    @SerialName("sort_order") val sortOrder: Int = 0,
    val version: String = "",
    @SerialName("review_status") val reviewStatus: String = "",
    val joined: Boolean = false,
)

@Serializable
data class CompetitionAccess(val allowed: Boolean = false, val reason: String = "")

@Serializable
data class CompetitionTrackPage(
    val tracks: List<CompetitionTrack> = emptyList(),
    val access: CompetitionAccess = CompetitionAccess(),
)

@Serializable
data class CompetitionNode(
    val id: Long,
    val code: String = "",
    @SerialName("subject_id") val subjectId: Int = 0,
    @SerialName("track_id") val trackId: Int = 0,
    @SerialName("parent_id") val parentId: Long? = null,
    val name: String = "",
    val level: Int = 0,
    @SerialName("sort_order") val sortOrder: Int = 0,
    @SerialName("competition_level") val competitionLevel: String = "",
    val summary: String = "",
)

@Serializable
data class CompetitionEdge(
    val id: Long,
    @SerialName("from_kp") val fromKp: Long = 0,
    @SerialName("to_kp") val toKp: Long = 0,
    val type: String = "",
    val weight: Double = 0.0,
    @SerialName("from_name") val fromName: String = "",
    @SerialName("to_name") val toName: String = "",
    @SerialName("crosses_curriculum") val crossesCurriculum: Boolean = false,
)

@Serializable
data class CompetitionTree(
    val track: CompetitionTrack,
    val nodes: List<CompetitionNode> = emptyList(),
    val edges: List<CompetitionEdge> = emptyList(),
)

@Serializable
data class CompetitionTag(
    val id: Int,
    val code: String = "",
    val facet: String = "",
    @SerialName("subject_id") val subjectId: Int = 0,
    @SerialName("track_id") val trackId: Int = 0,
    val name: String = "",
    val organizer: String = "",
    val stages: List<String> = emptyList(),
    @SerialName("whitelist_years") val whitelistYears: List<Int> = emptyList(),
    val visibility: String = "",
    val origin: String = "",
    @SerialName("sort_order") val sortOrder: Int = 0,
    val deprecated: Boolean = false,
)

@Serializable
data class CompetitionTagPage(
    val tags: List<CompetitionTag> = emptyList(),
    @SerialName("next_cursor") val nextCursor: String = "",
)

@Serializable
data class RichTextContent(val text: String = "", val latex: String = "")

@Serializable
data class ContentCodeBlock(
    val language: String = "",
    val source: String = "",
    val caption: String = "",
)

@Serializable
data class ContentRubricItem(val point: String = "", val score: Double = 0.0)

@Serializable
data class ContentProblemPart(
    val label: String = "",
    val prompt: RichTextContent = RichTextContent(),
    @SerialName("answer_type") val answerType: String = "",
    val options: List<String> = emptyList(),
    val answer: String = "",
    val solution: String = "",
    @SerialName("max_score") val maxScore: Double = 0.0,
    val rubric: List<ContentRubricItem> = emptyList(),
)

@Serializable
data class ContentProposedTag(
    val key: String = "",
    val facet: String = "",
    val name: String = "",
)

@Serializable
data class ContentProblem(
    val title: String = "",
    val stem: RichTextContent = RichTextContent(),
    @SerialName("code_blocks") val codeBlocks: List<ContentCodeBlock> = emptyList(),
    val images: List<String> = emptyList(),
    val parts: List<ContentProblemPart> = emptyList(),
    @SerialName("kp_ids") val kpIds: List<Long> = emptyList(),
    @SerialName("competition_level") val competitionLevel: String = "",
    val stages: List<String> = emptyList(),
    val difficulty: Int = 0,
    @SerialName("tag_ids") val tagIds: List<Int> = emptyList(),
    @SerialName("proposed_tags") val proposedTags: List<ContentProposedTag> = emptyList(),
    val provenance: JsonObject = JsonObject(emptyMap()),
    val rights: JsonObject = JsonObject(emptyMap()),
)

@Serializable
data class ContentPaperItem(
    @SerialName("content_id") val contentId: String = "",
    val revision: Int = 0,
)

@Serializable
data class ContentPaperSection(
    val title: String = "",
    val items: List<ContentPaperItem> = emptyList(),
)

@Serializable
data class ContentPaper(
    val title: String = "",
    @SerialName("contest_tag_id") val contestTagId: Int = 0,
    val year: Int = 0,
    val round: String = "",
    @SerialName("duration_minutes") val durationMinutes: Int = 0,
    val stages: List<String> = emptyList(),
    @SerialName("competition_level") val competitionLevel: String = "",
    @SerialName("track_id") val trackId: Int = 0,
    val sections: List<ContentPaperSection> = emptyList(),
    val instructions: String = "",
    val rights: JsonObject = JsonObject(emptyMap()),
)

@Serializable
data class ContentDocument(
    val id: String,
    val kind: String = "",
    @SerialName("subject_id") val subjectId: Int = 0,
    @SerialName("author_id") val authorId: String? = null,
    val revision: Int = 0,
    @SerialName("published_revision") val publishedRevision: Int? = null,
    val status: String = "",
    @SerialName("reviewer_id") val reviewerId: String? = null,
    @SerialName("review_note") val reviewNote: String = "",
    val origin: String = "",
    val problem: ContentProblem? = null,
    val paper: ContentPaper? = null,
) {
    val title: String get() = problem?.title ?: paper?.title ?: id
}

@Serializable
data class ContentPage(
    val items: List<ContentDocument> = emptyList(),
    @SerialName("can_review") val canReview: Boolean = false,
    @SerialName("can_manage_reviewers") val canManageReviewers: Boolean = false,
    @SerialName("has_more") val hasMore: Boolean = false,
    @SerialName("next_cursor") val nextCursor: String = "",
)

@Serializable
data class AttemptReview(
    @SerialName("attempt_id") val attemptId: String = "",
    @SerialName("reviewer_id") val reviewerId: String = "",
    @SerialName("score_ratio") val scoreRatio: Double = 0.0,
    val comment: String = "",
    val version: Int = 0,
)
