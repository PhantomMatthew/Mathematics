package server

import (
	"encoding/json"
	"time"

	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
)

// 本文件是 REST 响应的手写 DTO 层。凡是 protojson 直出与客户端解码不一致的地方
// 都在这里对齐（openapi.yaml + clients/ios Models + clients/android model 为准）：
//
//  1. int64 字段：protojson 把 int64 渲染成 JSON 字符串（如 kp_ids: ["1","2"]），
//     而 iOS（[Int64]）与 Android（List<Long>）都要求裸数字 → Mistake/KnowledgePoint 等
//     全部走手写 struct。
//  2. 分页包络：proto 是 {items, page:{next_cursor, has_more}} 嵌套，
//     openapi CursorPage 是顶层 {items, next_cursor, has_more} → 手写压平。
//  3. bytes 字段：protojson 会 base64，但 sync 的 payload/server_version 与 catalog
//     payload 在 REST 侧是内嵌 JSON 对象 → json.RawMessage 直通。
//  4. /review/today：proto TodayQueueItem 只有 plan+mistake_id，REST 要 {plan, mistake}
//     → 网关调 mistake-svc BatchGetMistakes 补全错题内容。
//  5. OverlayStatus 枚举 proto 值是 KP_MASTERED，openapi/客户端是 MASTERED → 映射。
//  6. bytes 之外的 protojson 直出仍用 UseProtoNames（snake_case，对齐 openapi）。

var pj = protojson.MarshalOptions{UseProtoNames: true}

// pjUnmarshalOptions 宽松反序列化：忽略未知字段（SYNC_PROTOCOL.md §10 只增不改不删），
// protojson 同时接受 snake_case proto 字段名与 camelCase JSON 名。
var pjUnmarshalOptions = protojson.UnmarshalOptions{DiscardUnknown: true}

// pjUnmarshal protojson 反序列化（REST JSON → proto 消息）。
func pjUnmarshal(b []byte, m proto.Message) error {
	return pjUnmarshalOptions.Unmarshal(b, m)
}

// pjRaw protojson 序列化为内嵌 JSON（snake_case）。
func pjRaw(m proto.Message) json.RawMessage {
	if m == nil {
		return nil
	}
	b, err := pj.Marshal(m)
	if err != nil {
		return nil
	}
	return b
}

// rfc3339 时间戳格式化（protojson 同款 RFC3339；iOS JSONCoding 兼容带/不带小数秒）。
func rfc3339(t *timestamppb.Timestamp) string {
	if t == nil {
		return ""
	}
	return t.AsTime().UTC().Format(time.RFC3339Nano)
}

// ---------- auth / users ----------

// restTokenPair 保证 ttl 字段始终出现（iOS TokenPair.accessTokenTTLS 是非可选 Int，
// protojson 省略零值会导致解码失败）。
type restTokenPair struct {
	AccessToken      string          `json:"access_token"`
	AccessTokenTTLS  int32           `json:"access_token_ttl_s"`
	RefreshToken     string          `json:"refresh_token"`
	RefreshTokenTTLS int32           `json:"refresh_token_ttl_s"`
	User             json.RawMessage `json:"user,omitempty"`
}

func tokenPairDTO(l *userv1.LoginResponse) restTokenPair {
	return restTokenPair{
		AccessToken:      l.AccessToken,
		AccessTokenTTLS:  l.AccessTokenTtlS,
		RefreshToken:     l.RefreshToken,
		RefreshTokenTTLS: l.RefreshTokenTtlS,
		User:             pjRaw(l.User),
	}
}

// ---------- mistake ----------

// restMistake 对齐 openapi Mistake / iOS Mistake / Android Mistake。
// kp_ids 必须裸 int64 数字（protojson 直出是字符串数组，两端都会解码失败）。
type restMistake struct {
	ID         string          `json:"id"`
	SubjectID  int32           `json:"subject_id"` // iOS 非可选：即使 0 也输出
	Content    json.RawMessage `json:"content"`    // iOS 非可选：至少 "{}"
	Mastery    string          `json:"mastery,omitempty"`
	OcrStatus  string          `json:"ocr_status,omitempty"`
	Source     string          `json:"source,omitempty"`
	Difficulty int32           `json:"difficulty,omitempty"`
	TagIDs     []string        `json:"tag_ids,omitempty"`
	KpIDs      []int64         `json:"kp_ids,omitempty"`
	CreatedAt  string          `json:"created_at,omitempty"`
	UpdatedAt  string          `json:"updated_at,omitempty"`
	ArchivedAt string          `json:"archived_at,omitempty"` // 未归档时缺省
	Provenance json.RawMessage `json:"provenance,omitempty"`
}

// restTag 对齐 openapi Tag；mistake_count 恒输出（0 也有意义）。
type restTag struct {
	ID           string `json:"id"`
	Name         string `json:"name"`
	Type         string `json:"type"`
	SortOrder    int32  `json:"sort_order"`
	System       bool   `json:"system"`
	MistakeCount int32  `json:"mistake_count"`
	CreatedAt    string `json:"created_at,omitempty"`
	UpdatedAt    string `json:"updated_at,omitempty"`
}

func tagDTO(t *mistakev1.Tag) restTag {
	return restTag{
		ID: t.Id, Name: t.Name, Type: t.Type, SortOrder: t.SortOrder, System: t.System,
		MistakeCount: t.MistakeCount, CreatedAt: rfc3339(t.CreatedAt), UpdatedAt: rfc3339(t.UpdatedAt),
	}
}

func masteryString(m commonv1.MasteryStatus) string {
	if m == commonv1.MasteryStatus_MASTERY_STATUS_UNSPECIFIED {
		return ""
	}
	return m.String() // UNMASTERED / REVIEWING / MASTERED
}

func mistakeDTO(m *mistakev1.Mistake) restMistake {
	content := pjRaw(m.Content)
	if content == nil {
		content = json.RawMessage("{}")
	}
	return restMistake{
		ID:         m.Id,
		SubjectID:  m.SubjectId,
		Content:    content,
		Mastery:    masteryString(m.Mastery),
		OcrStatus:  m.OcrStatus,
		Source:     m.Source,
		Difficulty: m.Difficulty,
		TagIDs:     m.TagIds,
		KpIDs:      m.KpIds,
		CreatedAt:  rfc3339(m.CreatedAt),
		UpdatedAt:  rfc3339(m.UpdatedAt),
		ArchivedAt: rfc3339(m.ArchivedAt),
		Provenance: pjRaw(m.Provenance),
	}
}

func mistakeListDTO(items []*mistakev1.Mistake) []restMistake {
	out := make([]restMistake, 0, len(items))
	for _, m := range items {
		out = append(out, mistakeDTO(m))
	}
	return out
}

// ---------- review ----------

// restReviewPlan 对齐 openapi ReviewPlan + 两端模型（含 proto 有而 openapi 未列的
// consecutive_remembered / mastery，iOS/Android 都声明了这两字段）。
// 数值与时间字段恒输出（iOS ReviewPlan 全部非可选）。
type restReviewPlan struct {
	ID                    string  `json:"id"`
	MistakeID             string  `json:"mistake_id"`
	NextReviewAt          string  `json:"next_review_at"`
	IntervalDays          float64 `json:"interval_days"`
	EaseFactor            float64 `json:"ease_factor"`
	ReviewCount           int32   `json:"review_count"`
	LapseCount            int32   `json:"lapse_count"`
	ConsecutiveRemembered int32   `json:"consecutive_remembered"`
	Mastery               string  `json:"mastery,omitempty"`
}

func reviewPlanDTO(p *reviewv1.ReviewPlan) restReviewPlan {
	next := rfc3339(p.NextReviewAt)
	if next == "" {
		// iOS nextReviewAt 非可选 Date：缺时间时给零值占位而不是省略字段
		next = time.Time{}.UTC().Format(time.RFC3339Nano)
	}
	return restReviewPlan{
		ID:                    p.Id,
		MistakeID:             p.MistakeId,
		NextReviewAt:          next,
		IntervalDays:          p.IntervalDays,
		EaseFactor:            p.EaseFactor,
		ReviewCount:           p.ReviewCount,
		LapseCount:            p.LapseCount,
		ConsecutiveRemembered: p.ConsecutiveRemembered,
		Mastery:               masteryString(p.Mastery),
	}
}

// restTodayItem /review/today 元素：{plan, mistake}。
// proto TodayQueueItem 只有 mistake_id，mistake 由网关经 mistake-svc BatchGetMistakes 补全
// （proto 注释也写明"mistake 内容由客户端本地库或 mistake-svc 补充"）。
type restTodayItem struct {
	Plan    restReviewPlan `json:"plan"`
	Mistake restMistake    `json:"mistake"`
}

type restTodayQueue struct {
	Items    []restTodayItem `json:"items"`
	NewQuota int32           `json:"new_quota"`
}

// ---------- practice ----------

// restPracticeSet 对齐 openapi PracticeSet（time_limit_s/score/finished_at nullable）。
type restPracticeSet struct {
	ID         string   `json:"id"`
	Title      string   `json:"title,omitempty"`
	Source     string   `json:"source,omitempty"` // MANUAL/KP/SMART；UNSPECIFIED 省略
	SubjectID  int32    `json:"subject_id"`
	Status     string   `json:"status,omitempty"`
	TotalCount int32    `json:"total_count"`
	TimeLimitS *int32   `json:"time_limit_s"`
	Score      *float64 `json:"score"`
	CreatedAt  string   `json:"created_at,omitempty"`
	FinishedAt *string  `json:"finished_at"`
}

func practiceSourceString(s practicev1.PracticeSource) string {
	if s == practicev1.PracticeSource_PRACTICE_SOURCE_UNSPECIFIED {
		return ""
	}
	return s.String()
}

func practiceStatusString(s practicev1.PracticeSetStatus) string {
	if s == practicev1.PracticeSetStatus_PRACTICE_SET_STATUS_UNSPECIFIED {
		return ""
	}
	return s.String()
}

func practiceSetDTO(s *practicev1.PracticeSet) restPracticeSet {
	var finishedAt *string
	if s.FinishedAt != nil {
		v := rfc3339(s.FinishedAt)
		finishedAt = &v
	}
	return restPracticeSet{
		ID:         s.Id,
		Title:      s.Title,
		Source:     practiceSourceString(s.Source),
		SubjectID:  s.SubjectId,
		Status:     practiceStatusString(s.Status),
		TotalCount: s.TotalCount,
		TimeLimitS: s.TimeLimitS,
		Score:      s.Score,
		CreatedAt:  rfc3339(s.CreatedAt),
		FinishedAt: finishedAt,
	}
}

type restOption struct {
	Key  string `json:"key"`
	Text string `json:"text"`
}

func optionsDTO(opts []*commonv1.Option) []restOption {
	if len(opts) == 0 {
		return nil
	}
	out := make([]restOption, 0, len(opts))
	for _, o := range opts {
		out = append(out, restOption{Key: o.Key, Text: o.Text})
	}
	return out
}

// restPracticeItemProblem 答题视图题目：只含题干字段（openapi 安全要点：
// 判分前不含 answer/analysis；服务端已脱敏，网关再裁剪一层）。
type restCodeBlock struct {
	Language string `json:"language,omitempty"`
	Source   string `json:"source,omitempty"`
	Caption  string `json:"caption,omitempty"`
}

type restPracticeItemProblem struct {
	ID              string          `json:"id"`
	StemText        string          `json:"stem_text,omitempty"`
	StemLatex       string          `json:"stem_latex,omitempty"`
	Images          []string        `json:"images,omitempty"`
	Options         []restOption    `json:"options,omitempty"`
	CodeBlocks      []restCodeBlock `json:"code_blocks,omitempty"`
	AnswerType      string          `json:"answer_type,omitempty"`
	PartPromptText  string          `json:"part_prompt_text,omitempty"`
	PartPromptLatex string          `json:"part_prompt_latex,omitempty"`
}

type restPracticeItemView struct {
	ItemID        string                  `json:"item_id"`
	Seq           int32                   `json:"seq"`
	Problem       restPracticeItemProblem `json:"problem"`
	PartLabel     string                  `json:"part_label,omitempty"`
	MaxScore      float64                 `json:"max_score,omitempty"`
	GroupSeq      int32                   `json:"group_seq,omitempty"`
	BankContentID string                  `json:"bank_content_id,omitempty"`
}

func practiceItemViewDTO(v *practicev1.PracticeItemView) restPracticeItemView {
	item := restPracticeItemView{
		ItemID: v.ItemId, Seq: v.Seq, PartLabel: v.PartLabel, MaxScore: v.MaxScore,
		GroupSeq: v.GroupSeq, BankContentID: v.BankContentId,
	}
	item.Problem.ID = v.ProblemId
	if c := v.Problem; c != nil {
		item.Problem.StemText = c.StemText
		item.Problem.StemLatex = c.StemLatex
		item.Problem.Images = c.Images
		item.Problem.Options = optionsDTO(c.Options)
		item.Problem.AnswerType = c.AnswerType
		item.Problem.PartPromptText = c.PartPromptText
		item.Problem.PartPromptLatex = c.PartPromptLatex
		for _, block := range c.CodeBlocks {
			item.Problem.CodeBlocks = append(item.Problem.CodeBlocks, restCodeBlock{
				Language: block.Language, Source: block.Source, Caption: block.Caption,
			})
		}
	}
	return item
}

// restPracticeResultProblem 成绩单题目：openapi 声明为 GeneratedProblem
// （{id, mistake_id, content, ai_generated, ...}），但 proto PracticeResultItem 只带
// ProblemContent 本体 + source_mistake_id + ai_generated_notice，没有 problem id —
// 这里输出 GeneratedProblem 形状、省略 id（proto 无此字段，见 practice.proto 注释取舍）。
type restPracticeResultProblem struct {
	MistakeID   string          `json:"mistake_id,omitempty"`
	Content     json.RawMessage `json:"content"`
	AIGenerated bool            `json:"ai_generated"`
}

type restPracticeResultItem struct {
	ItemID          string                    `json:"item_id"`
	Seq             int32                     `json:"seq"`
	Problem         restPracticeResultProblem `json:"problem"`
	UserAnswer      string                    `json:"user_answer"`
	IsCorrect       *bool                     `json:"is_correct"` // null = LLM 判分中
	GradedBy        string                    `json:"graded_by,omitempty"`
	GradingComment  string                    `json:"grading_comment,omitempty"`
	ScoreRatio      *float64                  `json:"score_ratio,omitempty"` // 得分率 0..1；待判分时省略
	Rubric          []restRubricPoint         `json:"rubric,omitempty"`      // 部分分得分点（仅 FINISHED 套卷）
	DurationMS      int32                     `json:"duration_ms"`
	SourceMistakeID string                    `json:"source_mistake_id,omitempty"`
	PartLabel       string                    `json:"part_label,omitempty"`
	MaxScore        float64                   `json:"max_score,omitempty"`
	Provisional     bool                      `json:"provisional,omitempty"`
	Review          *restAttemptReview        `json:"review,omitempty"`
	AttemptID       string                    `json:"attempt_id,omitempty"`
}

type restAttemptReview struct {
	AttemptID  string  `json:"attempt_id"`
	ReviewerID string  `json:"reviewer_id"`
	ScoreRatio float64 `json:"score_ratio"`
	Comment    string  `json:"comment,omitempty"`
	Version    int32   `json:"version"`
}

type restRubricPoint struct {
	Point   string `json:"point"`
	Awarded bool   `json:"awarded"`
	Reason  string `json:"reason,omitempty"`
}

func rubricDTO(points []*practicev1.RubricPoint) []restRubricPoint {
	if len(points) == 0 {
		return nil
	}
	out := make([]restRubricPoint, 0, len(points))
	for _, p := range points {
		out = append(out, restRubricPoint{Point: p.Point, Awarded: p.Awarded, Reason: p.Reason})
	}
	return out
}

func practiceResultItemDTO(it *practicev1.PracticeResultItem) restPracticeResultItem {
	content := pjRaw(it.Problem)
	if content == nil {
		content = json.RawMessage("{}")
	}
	var review *restAttemptReview
	if it.Review != nil {
		review = &restAttemptReview{
			AttemptID: it.Review.AttemptId, ReviewerID: it.Review.ReviewerId,
			ScoreRatio: it.Review.ScoreRatio, Comment: it.Review.Comment, Version: it.Review.Version,
		}
	}
	return restPracticeResultItem{
		ItemID: it.ItemId,
		Seq:    it.Seq,
		Problem: restPracticeResultProblem{
			MistakeID:   it.SourceMistakeId,
			Content:     content,
			AIGenerated: it.AiGeneratedNotice,
		},
		UserAnswer:      it.UserAnswer,
		IsCorrect:       it.IsCorrect,
		GradedBy:        it.GradedBy,
		GradingComment:  it.GradingComment,
		ScoreRatio:      it.ScoreRatio,
		Rubric:          rubricDTO(it.Rubric),
		DurationMS:      it.DurationMs,
		SourceMistakeID: it.SourceMistakeId,
		PartLabel:       it.PartLabel,
		MaxScore:        it.MaxScore,
		Provisional:     it.Provisional,
		Review:          review,
		AttemptID:       it.AttemptId,
	}
}

// ---------- knowledge ----------

// restKnowledgePoint 对齐 openapi KnowledgePoint（id/parent_id 是 int64，必须裸数字）。
// code/sort_order openapi 未列但 proto/种子数据有，附带输出（客户端宽松解码忽略）。
type restKnowledgePoint struct {
	ID         int64   `json:"id"`
	Code       string  `json:"code,omitempty"`
	SubjectID  int32   `json:"subject_id"`
	ParentID   *int64  `json:"parent_id"`
	Name       string  `json:"name"`
	Level      int32   `json:"level"`
	GradeRange []int32 `json:"grade_range,omitempty"`
	SortOrder  int32   `json:"sort_order,omitempty"`
	// 所属教材版本（0 = 旧数据未归属）；旧客户端忽略该字段
	CurriculumID int32 `json:"curriculum_id,omitempty"`
}

func kpDTO(kp *knowledgev1.KnowledgePoint) restKnowledgePoint {
	if kp == nil {
		return restKnowledgePoint{}
	}
	return restKnowledgePoint{
		ID:         kp.Id,
		Code:       kp.Code,
		SubjectID:  kp.SubjectId,
		ParentID:   kp.ParentId,
		Name:       kp.Name,
		Level:      kp.Level,
		GradeRange: kp.GradeRange,
		SortOrder:  kp.SortOrder,

		CurriculumID: kp.CurriculumId,
	}
}

func kpListDTO(kps []*knowledgev1.KnowledgePoint) []restKnowledgePoint {
	out := make([]restKnowledgePoint, 0, len(kps))
	for _, kp := range kps {
		out = append(out, kpDTO(kp))
	}
	return out
}

// overlayStatusString proto OverlayStatus.KP_MASTERED → openapi/客户端的 "MASTERED"。
func overlayStatusString(s knowledgev1.OverlayStatus) string {
	switch s {
	case knowledgev1.OverlayStatus_KP_MASTERED:
		return "MASTERED"
	case knowledgev1.OverlayStatus_HAS_MISTAKES:
		return "HAS_MISTAKES"
	case knowledgev1.OverlayStatus_WEAK:
		return "WEAK"
	case knowledgev1.OverlayStatus_UNTOUCHED:
		return "UNTOUCHED"
	default:
		return ""
	}
}

type restOverlay struct {
	MistakeCount    int32  `json:"mistake_count"`
	UnmasteredCount int32  `json:"unmastered_count"`
	Status          string `json:"status,omitempty"`
}

func overlayDTO(o *knowledgev1.Overlay) restOverlay {
	if o == nil {
		return restOverlay{}
	}
	return restOverlay{
		MistakeCount:    o.MistakeCount,
		UnmasteredCount: o.UnmasteredCount,
		Status:          overlayStatusString(o.Status),
	}
}

type restKnowledgeNode struct {
	Kp       restKnowledgePoint  `json:"kp"`
	Children []restKnowledgeNode `json:"children"`
	Overlay  restOverlay         `json:"overlay"`
}

func knowledgeNodeDTO(n *knowledgev1.KnowledgeNode) restKnowledgeNode {
	node := restKnowledgeNode{
		Kp:       kpDTO(n.Kp),
		Children: []restKnowledgeNode{},
		Overlay:  overlayDTO(n.Overlay),
	}
	for _, c := range n.Children {
		node.Children = append(node.Children, knowledgeNodeDTO(c))
	}
	return node
}

// ---------- stats ----------

// restWeaknessItem 对齐 openapi /stats/weakness 元素：{kp: KnowledgePoint, ...}。
// proto WeaknessItem 只有扁平的 kp_id/kp_name，组装成嵌套 kp 对象（仅 id/name 可得，
// 其余字段客户端宽松解码可缺省）。
type restWeaknessItem struct {
	Kp              restKnowledgePoint `json:"kp"`
	MistakeCount    int32              `json:"mistake_count"`
	UnmasteredCount int32              `json:"unmastered_count"`
	TotalLapses     int64              `json:"total_lapses"`
	WeaknessScore   float64            `json:"weakness_score"`
}

// ---------- 分页包络 ----------

// restPage openapi CursorPage 压平：{items, next_cursor, has_more}。
// proto 的 ListXxxResponse 是 {items, page:{next_cursor, has_more}} 嵌套，需压平。
// next_cursor 为空时输出 null（openapi nullable；Android/iOS 目前没有分页消费者）。
type restPage struct {
	Items      any     `json:"items"`
	NextCursor *string `json:"next_cursor"`
	HasMore    bool    `json:"has_more"`
}

func pageDTO(items any, nextCursor string, hasMore bool) restPage {
	var nc *string
	if nextCursor != "" {
		nc = &nextCursor
	}
	return restPage{Items: items, NextCursor: nc, HasMore: hasMore}
}
