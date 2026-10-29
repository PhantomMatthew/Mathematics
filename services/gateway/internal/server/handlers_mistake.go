package server

import (
	"encoding/json"
	"net/http"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// GET /mistakes → mistake.ListMistakes。
// 响应：proto 的 {items, page:{next_cursor, has_more}} 压平为 openapi CursorPage
// 顶层包络 {items, next_cursor, has_more}。
// 注意：Android ApiClient.listMistakes() 当前按裸 List<Mistake> 解码（与 openapi 包络
// 不一致，客户端侧待修），此处以 openapi + iOS 为准输出包络。
func (s *Server) handleListMistakes(w http.ResponseWriter, r *http.Request) {
	subjectID, ok := queryInt32(w, r, "subject_id", 0)
	if !ok {
		return
	}
	kpID, ok := queryInt64(w, r, "kp_id", 0)
	if !ok {
		return
	}
	limit, ok := queryInt32(w, r, "limit", 20)
	if !ok {
		return
	}
	q := r.URL.Query()
	req := &mistakev1.ListMistakesRequest{
		SubjectId: subjectID,
		KpId:      kpID,
		TagId:     q.Get("tag_id"),
		TagIds:    splitCSVParams(q["tag_ids"]),
		Q:         q.Get("q"),
		Archived:  q.Get("archived"),
		Page:      &commonv1.PageRequest{Cursor: q.Get("cursor"), Limit: limit},
	}
	var ok2 bool
	if req.CreatedFrom, ok2 = queryTime(w, r, "created_from"); !ok2 {
		return
	}
	if req.CreatedTo, ok2 = queryTime(w, r, "created_to"); !ok2 {
		return
	}
	// mastery 枚举字符串 → proto 枚举（UNKNOWN 值按 0 = 不筛选，宽松处理）
	if m := q.Get("mastery"); m != "" {
		req.Mastery = commonv1.MasteryStatus(commonv1.MasteryStatus_value[m])
	}
	resp, err := s.up.Mistake.ListMistakes(upstream.Context(r), req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	var nextCursor string
	var hasMore bool
	if resp.Page != nil {
		nextCursor, hasMore = resp.Page.NextCursor, resp.Page.HasMore
	}
	writeJSON(w, http.StatusOK, pageDTO(mistakeListDTO(resp.Items), nextCursor, hasMore))
}

// GET /mistakes/{id} → mistake.GetMistake。
func (s *Server) handleGetMistake(w http.ResponseWriter, r *http.Request) {
	resp, err := s.up.Mistake.GetMistake(upstream.Context(r), &mistakev1.GetMistakeRequest{Id: r.PathValue("id")})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, mistakeDTO(resp))
}

// DELETE /mistakes/{id}：mistake.v1 没有 DeleteMistake RPC——错题删除是离线优先的
// 同步行为（软删走 /sync/push op=delete，SYNC_PROTOCOL.md §7 矩阵），openapi 该路径
// 与 proto 能力不一致，网关返回 501 并指明正确通道。
func (s *Server) handleDeleteMistake(w http.ResponseWriter, r *http.Request) {
	writeError(w, r, http.StatusNotImplemented, "NOT_IMPLEMENTED",
		"错题删除走 /sync/push（scope=user_data, op=delete）；mistake.v1 无 DeleteMistake RPC")
}

// POST /mistakes/{id}/confirm-ocr → mistake.ConfirmOcr（在线动作）。
// content 是 MistakeContent JSONB，直接 protojson 反序列化为 common.v1.ProblemContent
// （protojson 同时接受 snake_case proto 名与 camelCase JSON 名）。
func (s *Server) handleConfirmOcr(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Content  json.RawMessage `json:"content"`
		KpIDs    []int64         `json:"kp_ids"`
		Accepted bool            `json:"accepted"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	req := &mistakev1.ConfirmOcrRequest{Id: r.PathValue("id"), KpIds: body.KpIDs, Accepted: body.Accepted}
	if len(body.Content) > 0 {
		content := &commonv1.ProblemContent{}
		if err := pjUnmarshal(body.Content, content); err != nil {
			writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "content 不是合法 ProblemContent: "+err.Error())
			return
		}
		req.Content = content
	}
	resp, err := s.up.Mistake.ConfirmOcr(upstream.Context(r), req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, mistakeDTO(resp))
}
