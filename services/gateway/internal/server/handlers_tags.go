package server

import (
	"net/http"
	"strings"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// splitCSVParams 支持 ?tag_ids=a,b 与 ?tag_ids=a&tag_ids=b 两种写法。
func splitCSVParams(vals []string) []string {
	var out []string
	for _, v := range vals {
		for _, p := range strings.Split(v, ",") {
			if p = strings.TrimSpace(p); p != "" {
				out = append(out, p)
			}
		}
	}
	return out
}

// queryTime 解析 RFC3339 查询参数；缺省返回 nil，非法写 400。
func queryTime(w http.ResponseWriter, r *http.Request, name string) (*timestamppb.Timestamp, bool) {
	raw := r.URL.Query().Get(name)
	if raw == "" {
		return nil, true
	}
	t, err := time.Parse(time.RFC3339Nano, raw)
	if err != nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", name+" 必须是 RFC3339 时间")
		return nil, false
	}
	return timestamppb.New(t), true
}

// GET /tags → mistake.ListTags（自有 + 系统预置，带使用计数）。
func (s *Server) handleListTags(w http.ResponseWriter, r *http.Request) {
	resp, err := s.up.Mistake.ListTags(upstream.Context(r), &mistakev1.ListTagsRequest{})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	items := make([]restTag, 0, len(resp.Items))
	for _, t := range resp.Items {
		items = append(items, tagDTO(t))
	}
	writeJSON(w, http.StatusOK, map[string]any{"items": items})
}

// POST /tags {id?, name, sort_order?} → mistake.CreateTag。
func (s *Server) handleCreateTag(w http.ResponseWriter, r *http.Request) {
	var body struct {
		ID        string `json:"id"`
		Name      string `json:"name"`
		SortOrder int32  `json:"sort_order"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	resp, err := s.up.Mistake.CreateTag(upstream.Context(r), &mistakev1.CreateTagRequest{
		Id: body.ID, Name: body.Name, SortOrder: body.SortOrder,
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusCreated, tagDTO(resp))
}

// PATCH /tags/{id} {name?, sort_order?} → mistake.UpdateTag（重命名/排序）。
func (s *Server) handleUpdateTag(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Name      *string `json:"name"`
		SortOrder *int32  `json:"sort_order"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	resp, err := s.up.Mistake.UpdateTag(upstream.Context(r), &mistakev1.UpdateTagRequest{
		Id: r.PathValue("id"), Name: body.Name, SortOrder: body.SortOrder,
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, tagDTO(resp))
}

// DELETE /tags/{id} → mistake.DeleteTag（软删并从错题摘除，幂等）。
func (s *Server) handleDeleteTag(w http.ResponseWriter, r *http.Request) {
	resp, err := s.up.Mistake.DeleteTag(upstream.Context(r), &mistakev1.DeleteTagRequest{Id: r.PathValue("id")})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"detached_mistakes": resp.DetachedMistakes})
}

type restBatchItem struct {
	ID      string `json:"id"`
	Status  string `json:"status"` // ok / not_found / error
	Changed bool   `json:"changed"`
	Code    string `json:"code,omitempty"`
	Message string `json:"message,omitempty"`
	SyncSeq int64  `json:"sync_seq,omitempty"`
}

func batchItemDTO(b *mistakev1.BatchItemResult) restBatchItem {
	return restBatchItem{ID: b.Id, Status: b.Status, Changed: b.Changed, Code: b.Code, Message: b.Message, SyncSeq: b.SyncSeq}
}

// POST /mistakes/batch {ids, action, tag_id?} → mistake.BatchMistakeAction。
// 整体 200，逐项结果在 results（部分成功）；请求级错误（空/超限/非法 action/标签不可用）走错误体。
func (s *Server) handleBatchMistakes(w http.ResponseWriter, r *http.Request) {
	var body struct {
		IDs    []string `json:"ids"`
		Action string   `json:"action"`
		TagID  string   `json:"tag_id"`
	}
	if !decodeJSON(w, r, &body) {
		return
	}
	resp, err := s.up.Mistake.BatchMistakeAction(upstream.Context(r), &mistakev1.BatchMistakeActionRequest{
		Ids: body.IDs, Action: body.Action, TagId: body.TagID,
	})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	results := make([]restBatchItem, 0, len(resp.Results))
	succeeded := 0
	for _, it := range resp.Results {
		results = append(results, batchItemDTO(it))
		if it.Status == "ok" {
			succeeded++
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"results": results, "succeeded": succeeded, "failed": len(results) - succeeded,
	})
}

// PUT|DELETE /mistakes/{id}/tags/{tag_id}：单条打/去标签（幂等），复用批量实现，返回最新错题。
func (s *Server) handleMistakeTag(action string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		ctx := upstream.Context(r)
		id := r.PathValue("id")
		resp, err := s.up.Mistake.BatchMistakeAction(ctx, &mistakev1.BatchMistakeActionRequest{
			Ids: []string{id}, Action: action, TagId: r.PathValue("tag_id"),
		})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		it := resp.Results[0]
		switch it.Status {
		case "not_found":
			writeError(w, r, http.StatusNotFound, "NOT_FOUND", "错题不存在")
			return
		case "error":
			code := http.StatusConflict
			if it.Code == "VALIDATION_FAILED" {
				code = http.StatusBadRequest
			} else if it.Code == "INTERNAL" {
				code = http.StatusInternalServerError
			}
			writeError(w, r, code, it.Code, it.Message)
			return
		}
		m, err := s.up.Mistake.GetMistake(ctx, &mistakev1.GetMistakeRequest{Id: id})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		writeJSON(w, http.StatusOK, mistakeDTO(m))
	}
}
