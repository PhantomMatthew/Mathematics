package server

import (
	"encoding/json"
	"net/http"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// ---------- stats ----------

// GET /stats/overview → stats.GetOverview（全 int32/double 标量，protojson 直出）。
func (s *Server) handleStatsOverview(w http.ResponseWriter, r *http.Request) {
	resp, err := s.up.Stats.GetOverview(upstream.Context(r), &statsv1.GetOverviewRequest{})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, pjRaw(resp))
}

// GET /stats/weakness?subject_id=&top= → stats.GetWeakness。
// openapi 元素是 {kp: KnowledgePoint, ...} 嵌套，proto 是扁平 kp_id/kp_name → 手写组装。
// subject_id 缺省/0 = 全部科目（stats SQL 支持 0=不过滤，见 stats.sql ListKpWeakness）；
// 此时响应项的 kp.subject_id 只能回 0（GetWeakness 未返回每行的 subject_id），
// 客户端需要精确科目时应显式传 subject_id。
func (s *Server) handleStatsWeakness(w http.ResponseWriter, r *http.Request) {
	subjectID, ok := queryInt32(w, r, "subject_id", 0)
	if !ok {
		return
	}
	top, ok := queryInt32(w, r, "top", 8)
	if !ok {
		return
	}
	resp, err := s.up.Stats.GetWeakness(upstream.Context(r), &statsv1.GetWeaknessRequest{SubjectId: subjectID, Top: top})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	items := make([]restWeaknessItem, 0, len(resp.Items))
	for _, it := range resp.Items {
		items = append(items, restWeaknessItem{
			Kp:              restKnowledgePoint{ID: it.KpId, Name: it.KpName, SubjectID: subjectID},
			MistakeCount:    it.MistakeCount,
			UnmasteredCount: it.UnmasteredCount,
			TotalLapses:     it.TotalLapses,
			WeaknessScore:   it.WeaknessScore,
		})
	}
	writeJSON(w, http.StatusOK, struct {
		Items []restWeaknessItem `json:"items"`
	}{Items: items})
}

// GET /stats/trend?range=&subject_id= → stats.GetTrend（points 全标量，protojson 直出）。
func (s *Server) handleStatsTrend(w http.ResponseWriter, r *http.Request) {
	subjectID, ok := queryInt32(w, r, "subject_id", 0)
	if !ok {
		return
	}
	rng := r.URL.Query().Get("range")
	if rng == "" {
		rng = "week"
	}
	resp, err := s.up.Stats.GetTrend(upstream.Context(r), &statsv1.GetTrendRequest{Range: rng, SubjectId: subjectID})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, pjRaw(resp))
}

// ---------- export ----------

// POST /exports → export.CreateExport；202 {export_id, status}。
func (s *Server) handleCreateExport(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Type    string `json:"type"`
		Filters *struct {
			SubjectID int32    `json:"subject_id"`
			KpIDs     []int64  `json:"kp_ids"`
			Mastery   []string `json:"mastery"`
			DateFrom  string   `json:"date_from"`
			DateTo    string   `json:"date_to"`
		} `json:"filters"`
		Options *struct {
			IncludeAnswers bool   `json:"include_answers"`
			Shuffle        bool   `json:"shuffle"`
			QuestionLimit  *int32 `json:"question_limit"`
		} `json:"options"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	typ, known := exportv1.ExportType_value[body.Type]
	if !known || typ == int32(exportv1.ExportType_EXPORT_TYPE_UNSPECIFIED) {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "type 必须是 WORKBOOK/RETEST_PAPER")
		return
	}
	req := &exportv1.CreateExportRequest{Type: exportv1.ExportType(typ)}
	if body.Filters != nil {
		req.Filters = &exportv1.ExportFilters{
			SubjectId: body.Filters.SubjectID,
			KpIds:     body.Filters.KpIDs,
			Mastery:   body.Filters.Mastery,
			DateFrom:  body.Filters.DateFrom,
			DateTo:    body.Filters.DateTo,
		}
	}
	if body.Options != nil {
		req.Options = &exportv1.ExportOptions{
			IncludeAnswers: body.Options.IncludeAnswers,
			Shuffle:        body.Options.Shuffle,
			QuestionLimit:  body.Options.QuestionLimit,
		}
	}
	resp, err := s.up.Export.CreateExport(upstream.Context(r), req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusAccepted, pjRaw(resp))
}

// GET /exports → export.ListExports；压平分页包络。
// ExportJob 字段全标量（枚举字符串化），protojson 直出单个 item。
func (s *Server) handleListExports(w http.ResponseWriter, r *http.Request) {
	limit, ok := queryInt32(w, r, "limit", 20)
	if !ok {
		return
	}
	resp, err := s.up.Export.ListExports(upstream.Context(r), &exportv1.ListExportsRequest{
		Page: &commonv1.PageRequest{Cursor: r.URL.Query().Get("cursor"), Limit: limit},
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	items := make([]json.RawMessage, 0, len(resp.Items))
	for _, it := range resp.Items {
		items = append(items, pjRaw(it))
	}
	var nextCursor string
	var hasMore bool
	if resp.Page != nil {
		nextCursor, hasMore = resp.Page.NextCursor, resp.Page.HasMore
	}
	writeJSON(w, http.StatusOK, pageDTO(items, nextCursor, hasMore))
}

// GET /exports/{id} → export.GetExport。
func (s *Server) handleGetExport(w http.ResponseWriter, r *http.Request) {
	resp, err := s.up.Export.GetExport(upstream.Context(r), &exportv1.GetExportRequest{Id: r.PathValue("id")})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, pjRaw(resp))
}
