package server

import (
	"fmt"
	"net/http"
	"strconv"
	"strings"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	course "github.com/phantommatthew/mathematics/pkg/curriculum"
	"github.com/phantommatthew/mathematics/pkg/education"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// catalogETag catalog 版本的 ETag 值（与 knowledge-svc CatalogPull 的 etag 格式一致：
// 带引号的 HTTP 实体标签 "catalog-v<version>"；Android 测试期望该格式）。
func catalogETag(version int64) string {
	return fmt.Sprintf(`"catalog-v%d"`, version)
}

// etagMatch If-None-Match 命中判断（容忍客户端回传时带/不带引号、多值逗号分隔）。
func etagMatch(ifNoneMatch, etag string) bool {
	if ifNoneMatch == "" || etag == "" {
		return false
	}
	unquoted := strings.Trim(etag, `"`)
	for _, candidate := range strings.Split(ifNoneMatch, ",") {
		candidate = strings.TrimSpace(candidate)
		if candidate == etag || candidate == unquoted || strings.Trim(candidate, `"`) == unquoted {
			return true
		}
	}
	return false
}

// GET /knowledge/tree?subject_id= → knowledge.GetTree。
// openapi 字段名是 version（不是 proto 的 catalog_version），并写 ETag 响应头
// （"catalog-v<version>"）；If-None-Match 命中返回 304。
func (s *Server) handleKnowledgeTree(w http.ResponseWriter, r *http.Request) {
	subjectID, ok := queryInt32(w, r, "subject_id", 0)
	if !ok {
		return
	}
	if subjectID == 0 {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "subject_id 必填")
		return
	}
	// curriculum_id 缺省/0 = 用户所选版本（未选则全部）；-1 = 强制全部版本
	curriculumID, ok := queryInt32(w, r, "curriculum_id", 0)
	if !ok {
		return
	}
	stage, ok := curriculumStageQuery(w, r)
	if !ok {
		return
	}
	resp, err := s.up.Knowledge.GetTree(upstream.Context(r), &knowledgev1.GetTreeRequest{
		SubjectId: subjectID, CurriculumId: curriculumID, Stage: stage})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	etag := catalogETag(resp.CatalogVersion)
	if stage != "" {
		etag = fmt.Sprintf(`"catalog-v%d-subject%d-curriculum%d-stage-%s"`, resp.CatalogVersion, subjectID, resp.CurriculumId, stage)
	}
	w.Header().Set("ETag", etag)
	if etagMatch(r.Header.Get("If-None-Match"), etag) {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	nodes := make([]restKnowledgeNode, 0, len(resp.Nodes))
	for _, n := range resp.Nodes {
		nodes = append(nodes, knowledgeNodeDTO(n))
	}
	writeJSON(w, http.StatusOK, struct {
		SubjectID    int32               `json:"subject_id"`
		Version      int64               `json:"version"`
		CurriculumID int32               `json:"curriculum_id"`
		Nodes        []restKnowledgeNode `json:"nodes"`
	}{SubjectID: resp.SubjectId, Version: resp.CatalogVersion, CurriculumID: resp.CurriculumId, Nodes: nodes})
}

// GET /knowledge/points/{id} → knowledge.GetPoint。
// openapi 的 my_stats 写的是 {mistake_count, mastery_rate, total_lapses}，
// 但 proto KnowledgePointDetail.my_stats 是 Overlay {mistake_count, unmastered_count, status}
// ——两端客户端均未消费该端点，以 proto 能力为准输出，openapi 字段差异在此注明。
func (s *Server) handleKnowledgePoint(w http.ResponseWriter, r *http.Request) {
	id, err := pathInt64(r, "id")
	if err != nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "id 必须是整数")
		return
	}
	resp, err := s.up.Knowledge.GetPoint(upstream.Context(r), &knowledgev1.GetPointRequest{Id: id})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, struct {
		Kp         restKnowledgePoint   `json:"kp"`
		Summary    string               `json:"summary"`
		Formulas   []string             `json:"formulas"`
		Examples   []string             `json:"examples"`
		Prereqs    []restKnowledgePoint `json:"prereqs"`
		Successors []restKnowledgePoint `json:"successors"`
		MyStats    restOverlay          `json:"my_stats"`
	}{
		Kp:         kpDTO(resp.Kp),
		Summary:    resp.Summary,
		Formulas:   resp.Formulas,
		Examples:   resp.Examples,
		Prereqs:    kpListDTO(resp.Prereqs),
		Successors: kpListDTO(resp.Successors),
		MyStats:    overlayDTO(resp.MyStats),
	})
}

// GET /knowledge/points/{id}/lineage → knowledge.GetLineage（前置链 + 后继）。
func (s *Server) handleKnowledgeLineage(w http.ResponseWriter, r *http.Request) {
	id, err := pathInt64(r, "id")
	if err != nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "id 必须是整数")
		return
	}
	maxDepth, ok := queryInt32(w, r, "max_depth", 6)
	if !ok {
		return
	}
	direction := r.URL.Query().Get("direction")
	if direction == "" {
		direction = "both"
	}
	resp, err := s.up.Knowledge.GetLineage(upstream.Context(r), &knowledgev1.GetLineageRequest{
		Id: id, Direction: direction, MaxDepth: maxDepth,
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	toNodes := func(nodes []*knowledgev1.LineageNode) []restLineageNode {
		out := make([]restLineageNode, 0, len(nodes))
		for _, n := range nodes {
			out = append(out, restLineageNode{
				Kp:       kpDTO(n.Kp),
				Depth:    n.Depth,
				EdgeType: n.EdgeType,
				MyStatus: overlayStatusString(n.MyStatus),
			})
		}
		return out
	}
	writeJSON(w, http.StatusOK, struct {
		RootID      int64             `json:"root_id"`
		PrereqChain []restLineageNode `json:"prereq_chain"`
		Successors  []restLineageNode `json:"successors"`
	}{RootID: resp.RootId, PrereqChain: toNodes(resp.PrereqChain), Successors: toNodes(resp.Successors)})
}

type restLineageNode struct {
	Kp       restKnowledgePoint `json:"kp"`
	Depth    int32              `json:"depth"`
	EdgeType string             `json:"edge_type,omitempty"`
	MyStatus string             `json:"my_status,omitempty"`
}

// GET /knowledge/points/{id}/diagnosis → knowledge.GetDiagnosis（薄弱前置诊断）。
func (s *Server) handleKnowledgeDiagnosis(w http.ResponseWriter, r *http.Request) {
	id, err := pathInt64(r, "id")
	if err != nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "id 必须是整数")
		return
	}
	resp, err := s.up.Knowledge.GetDiagnosis(upstream.Context(r), &knowledgev1.GetDiagnosisRequest{Id: id})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	weak := make([]restWeakPrereq, 0, len(resp.WeakPrereqs))
	for _, wp := range resp.WeakPrereqs {
		weak = append(weak, restWeakPrereq{
			Kp:              kpDTO(wp.Kp),
			Depth:           wp.Depth,
			UnmasteredCount: wp.UnmasteredCount,
			TotalLapses:     wp.TotalLapses,
		})
	}
	writeJSON(w, http.StatusOK, struct {
		KpID         int64            `json:"kp_id"`
		ResolvedKpID int64            `json:"resolved_kp_id"`
		WeakPrereqs  []restWeakPrereq `json:"weak_prereqs"`
		Advice       string           `json:"advice"`
	}{KpID: resp.KpId, ResolvedKpID: resp.ResolvedKpId, WeakPrereqs: weak, Advice: resp.Advice})
}

type restWeakPrereq struct {
	Kp              restKnowledgePoint `json:"kp"`
	Depth           int32              `json:"depth"`
	UnmasteredCount int32              `json:"unmastered_count"`
	TotalLapses     int64              `json:"total_lapses"`
}

// pathInt64 解析整型路径参数。
func pathInt64(r *http.Request, name string) (int64, error) {
	return strconv.ParseInt(r.PathValue(name), 10, 64)
}

type restCurriculum struct {
	ID         int32           `json:"id"`
	SubjectID  int32           `json:"subject_id"`
	Code       string          `json:"code"`
	Name       string          `json:"name"`
	Publisher  string          `json:"publisher"`
	Stage      string          `json:"stage"`
	SortOrder  int32           `json:"sort_order"`
	Deprecated bool            `json:"deprecated"`
	Metadata   course.Metadata `json:"metadata"`
}

type restUserCurriculum struct {
	SubjectID    int32 `json:"subject_id"`
	CurriculumID int32 `json:"curriculum_id"`
}

func userCurriculaDTO(resp *knowledgev1.GetUserCurriculaResponse) []restUserCurriculum {
	out := make([]restUserCurriculum, 0, len(resp.GetSelections()))
	for _, sel := range resp.GetSelections() {
		out = append(out, restUserCurriculum{SubjectID: sel.SubjectId, CurriculumID: sel.CurriculumId})
	}
	return out
}

// GET /knowledge/curricula?subject_id= → knowledge.ListCurricula + GetUserCurricula。
// 返回教材版本列表与当前用户在各学科的选择（无选择的学科不出现 = 使用全部版本）。
func (s *Server) handleKnowledgeCurricula(w http.ResponseWriter, r *http.Request) {
	subjectID, ok := queryInt32(w, r, "subject_id", 0)
	if !ok {
		return
	}
	stage, ok := curriculumStageQuery(w, r)
	if !ok {
		return
	}
	ctx := upstream.Context(r)
	list, err := s.up.Knowledge.ListCurricula(ctx, &knowledgev1.ListCurriculaRequest{SubjectId: subjectID, Stage: stage})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	sels, err := s.up.Knowledge.GetUserCurricula(ctx, &knowledgev1.GetUserCurriculaRequest{})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	curricula := make([]restCurriculum, 0, len(list.Curricula))
	for _, c := range list.Curricula {
		m := c.GetMetadata()
		curricula = append(curricula, restCurriculum{
			ID: c.Id, SubjectID: c.SubjectId, Code: c.Code, Name: c.Name, Publisher: c.Publisher,
			Stage: c.Stage, SortOrder: c.SortOrder, Deprecated: c.Deprecated,
			Metadata: (course.Metadata{
				Version: m.GetVersion(), GradeMin: int(m.GetGradeMin()), GradeMax: int(m.GetGradeMax()),
				CourseScope: m.GetCourseScope(), ReviewStatus: m.GetReviewStatus(), BasedOn: m.GetBasedOn(),
				ReviewedBy: m.GetReviewedBy(), ReviewedAt: m.GetReviewedAt(),
			}).WithDefaults(c.Stage),
		})
	}
	writeJSON(w, http.StatusOK, struct {
		Curricula  []restCurriculum     `json:"curricula"`
		Selections []restUserCurriculum `json:"selections"`
	}{Curricula: curricula, Selections: userCurriculaDTO(sels)})
}

func curriculumStageQuery(w http.ResponseWriter, r *http.Request) (string, bool) {
	stage := r.URL.Query().Get("stage")
	if stage != "" && !education.ValidStage(stage) {
		writeError(w, r, http.StatusBadRequest, "INVALID_STAGE", "stage 须为 primary、junior 或 senior")
		return "", false
	}
	return stage, true
}

// PUT /knowledge/curricula/selection {subject_id, curriculum_id} → knowledge.SetUserCurriculum。
// curriculum_id 为 0 或 null 清除选择。只影响候选/推荐偏好，不改动任何错题的知识点关联。
func (s *Server) handleSetCurriculumSelection(w http.ResponseWriter, r *http.Request) {
	var body struct {
		SubjectID    int32 `json:"subject_id"`
		CurriculumID int32 `json:"curriculum_id"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	if body.SubjectID == 0 {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "subject_id 必填")
		return
	}
	resp, err := s.up.Knowledge.SetUserCurriculum(upstream.Context(r), &knowledgev1.SetUserCurriculumRequest{
		SubjectId: body.SubjectID, CurriculumId: body.CurriculumID})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, struct {
		Selections []restUserCurriculum `json:"selections"`
	}{Selections: userCurriculaDTO(resp)})
}

// GET /knowledge/points/{id}/mappings → knowledge.GetKpMappings（跨教材版本的等价/部分等价知识点）。
func (s *Server) handleKnowledgeMappings(w http.ResponseWriter, r *http.Request) {
	id, err := pathInt64(r, "id")
	if err != nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "id 必须是整数")
		return
	}
	resp, err := s.up.Knowledge.GetKpMappings(upstream.Context(r), &knowledgev1.GetKpMappingsRequest{Id: id})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	type mapping struct {
		Kp       restKnowledgePoint `json:"kp"`
		Relation string             `json:"relation"`
		Weight   float32            `json:"weight"`
	}
	out := make([]mapping, 0, len(resp.Mappings))
	for _, m := range resp.Mappings {
		out = append(out, mapping{Kp: kpDTO(m.Kp), Relation: m.Relation, Weight: m.Weight})
	}
	writeJSON(w, http.StatusOK, struct {
		KpID     int64     `json:"kp_id"`
		Mappings []mapping `json:"mappings"`
	}{KpID: resp.KpId, Mappings: out})
}
