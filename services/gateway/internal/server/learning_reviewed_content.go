package server

import (
	"context"
	"encoding/json"
	"net/http"
	"time"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

func (s *Server) remediationReviewedContent(r *http.Request, response *mistakev1.NotebookResponse) {
	if s.up.Knowledge == nil {
		return
	}
	var root map[string]json.RawMessage
	if json.Unmarshal(response.Payload, &root) != nil {
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()
	type result struct {
		items json.RawMessage
		state string
	}
	cache := map[int64]result{}
	truncated := false
	var visit func(json.RawMessage) json.RawMessage
	visit = func(raw json.RawMessage) json.RawMessage {
		var points []map[string]json.RawMessage
		if json.Unmarshal(raw, &points) != nil {
			return raw
		}
		for _, point := range points {
			var kp int64
			if json.Unmarshal(point["id"], &kp) == nil && kp > 0 {
				saved, exists := cache[kp]
				if !exists && len(cache) < 8 {
					saved = result{items: json.RawMessage("[]"), state: "unavailable"}
					body, _ := json.Marshal(map[string]any{"kp_id": kp, "scope": "published", "limit": 2})
					resp, err := s.up.Knowledge.Content(upstream.Context(r.WithContext(ctx)),
						&knowledgev1.ContentRequest{Operation: "content.list", Payload: body})
					if err == nil {
						var page struct {
							Items json.RawMessage `json:"items"`
						}
						if json.Unmarshal(resp.Payload, &page) == nil && len(page.Items) > 0 {
							saved = result{items: page.Items, state: "available"}
						}
					}
					cache[kp] = saved
					exists = true
				}
				if exists {
					point["reviewed_lessons"] = saved.items
					point["reviewed_lessons_status"], _ = json.Marshal(saved.state)
				} else {
					truncated = true
					point["reviewed_lessons_status"] = json.RawMessage(`"not_loaded"`)
				}
			}
			if children := point["prerequisites"]; len(children) > 0 {
				point["prerequisites"] = visit(children)
			}
		}
		updated, err := json.Marshal(points)
		if err != nil {
			return raw
		}
		return updated
	}
	if points := root["knowledge_points"]; len(points) > 0 {
		root["knowledge_points"] = visit(points)
	}
	root["reviewed_lessons_truncated"], _ = json.Marshal(truncated)
	root["reviewed_lessons_knowledge_point_limit"] = json.RawMessage("8")
	if updated, err := json.Marshal(root); err == nil {
		response.Payload = updated
	}
}
