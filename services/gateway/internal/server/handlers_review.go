package server

import (
	"net/http"
	"time"

	"github.com/google/uuid"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// GET /review/today?limit= → review.GetTodayQueue。
// proto TodayQueueItem 只有 plan + mistake_id，而 REST/客户端要 {plan, mistake}：
// 网关调 mistake-svc BatchGetMistakes 补全错题内容（iOS TodayReviewItem.mistake 非可选，
// 补全失败则整体报错，不下发残缺的队列项）。
func (s *Server) handleReviewToday(w http.ResponseWriter, r *http.Request) {
	limit, ok := queryInt32(w, r, "limit", 50)
	if !ok {
		return
	}
	ctx := upstream.Context(r)
	resp, err := s.up.Review.GetTodayQueue(ctx, &reviewv1.GetTodayQueueRequest{Limit: limit})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}

	// 批量取错题内容（去重）
	ids := make([]string, 0, len(resp.Items))
	seen := map[string]bool{}
	for _, it := range resp.Items {
		if it.MistakeId != "" && !seen[it.MistakeId] {
			seen[it.MistakeId] = true
			ids = append(ids, it.MistakeId)
		}
	}
	byID := map[string]*mistakev1.Mistake{}
	if len(ids) > 0 {
		batch, err := s.up.Mistake.BatchGetMistakes(ctx, &mistakev1.BatchGetMistakesRequest{Ids: ids})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		for _, m := range batch.Items {
			byID[m.Id] = m
		}
	}

	out := restTodayQueue{Items: []restTodayItem{}, NewQuota: resp.NewQuota}
	for _, it := range resp.Items {
		m := byID[it.MistakeId]
		if m == nil {
			// 错题可能已删：输出占位（iOS mistake 非可选），客户端按 id 兜底本地库
			m = &mistakev1.Mistake{Id: it.MistakeId}
		}
		out.Items = append(out.Items, restTodayItem{Plan: reviewPlanDTO(it.Plan), Mistake: mistakeDTO(m)})
	}
	writeJSON(w, http.StatusOK, out)
}

// POST /review/logs → review.SubmitReviewLog（在线直传；离线走 /sync/push）。
// REST body 无 id/reviewed_at（openapi），id 由网关生成 UUID v4（等价客户端生成语义），
// reviewed_at 取网关当前时间（服务端会校验时钟偏移，SYNC_PROTOCOL.md §6.2）。
func (s *Server) handleSubmitReviewLog(w http.ResponseWriter, r *http.Request) {
	var body struct {
		PlanID     string `json:"plan_id"`
		MistakeID  string `json:"mistake_id"`
		Grade      string `json:"grade"`
		DurationMS int32  `json:"duration_ms"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	grade, known := commonv1.ReviewGrade_value[body.Grade]
	if !known || grade == int32(commonv1.ReviewGrade_REVIEW_GRADE_UNSPECIFIED) {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "grade 必须是 FORGOT/FUZZY/REMEMBERED")
		return
	}
	resp, err := s.up.Review.SubmitReviewLog(upstream.Context(r), &reviewv1.SubmitReviewLogRequest{
		Id:         uuid.NewString(),
		PlanId:     body.PlanID,
		MistakeId:  body.MistakeID,
		Grade:      commonv1.ReviewGrade(grade),
		DurationMs: body.DurationMS,
		ReviewedAt: timestamppb.New(time.Now()),
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, reviewPlanDTO(resp))
}
