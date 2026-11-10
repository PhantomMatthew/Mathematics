package server

import (
	"net/http"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// POST /practice/sets → practice.CreatePracticeSet（在线动作，异步生成）；202 {set_id, status}。
func (s *Server) handleCreatePracticeSet(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Source            string   `json:"source"`
		MistakeIDs        []string `json:"mistake_ids"`
		KpID              int64    `json:"kp_id"`
		PerMistake        int32    `json:"per_mistake"`
		TimeLimitS        *int32   `json:"time_limit_s"`
		BankPaperID       string   `json:"bank_paper_id"`
		BankPaperRevision int32    `json:"bank_paper_revision"`
		BankRequestID     string   `json:"bank_request_id"`
		BankProblems      []struct {
			ContentID string `json:"content_id"`
			Revision  int32  `json:"revision"`
		} `json:"bank_problems"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	source, known := practicev1.PracticeSource_value[body.Source]
	if !known || source == int32(practicev1.PracticeSource_PRACTICE_SOURCE_UNSPECIFIED) {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "source 必须是 MANUAL/KP/SMART/BANK")
		return
	}
	req := &practicev1.CreatePracticeSetRequest{
		Source:            practicev1.PracticeSource(source),
		MistakeIds:        body.MistakeIDs,
		KpId:              body.KpID,
		PerMistake:        body.PerMistake,
		TimeLimitS:        body.TimeLimitS,
		BankPaperId:       body.BankPaperID,
		BankPaperRevision: body.BankPaperRevision,
		BankRequestId:     body.BankRequestID,
	}
	for _, problem := range body.BankProblems {
		req.BankProblems = append(req.BankProblems, &practicev1.BankProblemRef{ContentId: problem.ContentID, Revision: problem.Revision})
	}
	resp, err := s.up.Practice.CreatePracticeSet(upstream.Context(r), req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	// protojson 直出：{set_id, status} 全标量，枚举按字符串（"GENERATING"）
	writeJSON(w, http.StatusAccepted, pjRaw(resp))
}

// GET /practice/sets → practice.ListPracticeSets；压平分页包络。
func (s *Server) handleListPracticeSets(w http.ResponseWriter, r *http.Request) {
	limit, ok := queryInt32(w, r, "limit", 20)
	if !ok {
		return
	}
	includeBank := r.URL.Query().Get("include_bank")
	req := &practicev1.ListPracticeSetsRequest{
		Page:        &commonv1.PageRequest{Cursor: r.URL.Query().Get("cursor"), Limit: limit},
		IncludeBank: includeBank == "true" || includeBank == "1",
	}
	if st := r.URL.Query().Get("status"); st != "" {
		req.Status = practicev1.PracticeSetStatus(practicev1.PracticeSetStatus_value[st])
	}
	resp, err := s.up.Practice.ListPracticeSets(upstream.Context(r), req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	items := make([]restPracticeSet, 0, len(resp.Items))
	for _, it := range resp.Items {
		items = append(items, practiceSetDTO(it))
	}
	var nextCursor string
	var hasMore bool
	if resp.Page != nil {
		nextCursor, hasMore = resp.Page.NextCursor, resp.Page.HasMore
	}
	writeJSON(w, http.StatusOK, pageDTO(items, nextCursor, hasMore))
}

// GET /practice/sets/{id} → practice.GetPracticeSet；{set, items}（答题视图已脱敏）。
func (s *Server) handleGetPracticeSet(w http.ResponseWriter, r *http.Request) {
	resp, err := s.up.Practice.GetPracticeSet(upstream.Context(r), &practicev1.GetPracticeSetRequest{Id: r.PathValue("id")})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	items := make([]restPracticeItemView, 0, len(resp.Items))
	for _, it := range resp.Items {
		items = append(items, practiceItemViewDTO(it))
	}
	writeJSON(w, http.StatusOK, struct {
		Set   restPracticeSet        `json:"set"`
		Items []restPracticeItemView `json:"items"`
	}{Set: practiceSetDTO(resp.Set), Items: items})
}

// POST /practice/sets/{id}/answers → practice.SubmitAnswers（交卷判分）。
func (s *Server) handleSubmitAnswers(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Answers []struct {
			ItemID     string `json:"item_id"`
			UserAnswer string `json:"user_answer"`
			DurationMS int32  `json:"duration_ms"`
			// attempt_id 客户端作答 UUID（幂等锚点，重试复用）；可省略（服务端生成，无幂等保护）
			AttemptID string `json:"attempt_id"`
		} `json:"answers"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	req := &practicev1.SubmitAnswersRequest{SetId: r.PathValue("id")}
	for _, a := range body.Answers {
		req.Answers = append(req.Answers, &practicev1.Answer{
			ItemId:     a.ItemID,
			UserAnswer: a.UserAnswer,
			DurationMs: a.DurationMS,
			AttemptId:  a.AttemptID,
		})
	}
	resp, err := s.up.Practice.SubmitAnswers(upstream.Context(r), req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	// {graded_auto, pending_llm, preliminary_score} 全标量，protojson 直出
	writeJSON(w, http.StatusOK, pjRaw(resp))
}

// GET /practice/sets/{id}/result → practice.GetResult；{set, items}（判分后含完整解答）。
func (s *Server) handleGetPracticeResult(w http.ResponseWriter, r *http.Request) {
	resp, err := s.up.Practice.GetResult(upstream.Context(r), &practicev1.GetResultRequest{Id: r.PathValue("id")})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	items := make([]restPracticeResultItem, 0, len(resp.Items))
	for _, it := range resp.Items {
		items = append(items, practiceResultItemDTO(it))
	}
	writeJSON(w, http.StatusOK, struct {
		Set      restPracticeSet          `json:"set"`
		Items    []restPracticeResultItem `json:"items"`
		Earned   *float64                 `json:"earned,omitempty"` // 已判分作答得分率之和；total 为已判分作答数
		Total    *int32                   `json:"total,omitempty"`
		MaxTotal *float64                 `json:"max_total,omitempty"`
	}{Set: practiceSetDTO(resp.Set), Items: items, Earned: resp.Earned, Total: resp.Total, MaxTotal: resp.MaxTotal})
}

// POST /practice/items/{id}/to-mistake → practice.ConvertItemToMistake。
// proto 只回 mistake_id，openapi 201 要完整 Mistake → 网关再调 mistake.GetMistake 取回。
func (s *Server) handleConvertToMistake(w http.ResponseWriter, r *http.Request) {
	ctx := upstream.Context(r)
	resp, err := s.up.Practice.ConvertItemToMistake(ctx, &practicev1.ConvertItemToMistakeRequest{ItemId: r.PathValue("id")})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	m, err := s.up.Mistake.GetMistake(ctx, &mistakev1.GetMistakeRequest{Id: resp.MistakeId})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, mistakeDTO(m))
}

// POST /practice/problems/{id}/report → practice.ReportProblem；204。
func (s *Server) handleReportProblem(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Reason     string   `json:"reason"`
		Categories []string `json:"categories"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if _, err := s.up.Practice.ReportProblem(upstream.Context(r), &practicev1.ReportProblemRequest{
		ProblemId:  r.PathValue("id"),
		Reason:     body.Reason,
		Categories: body.Categories,
	}); err != nil {
		writeRPCError(w, r, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
