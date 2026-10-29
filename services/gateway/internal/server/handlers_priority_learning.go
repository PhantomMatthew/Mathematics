package server

import (
	"encoding/json"
	"net/http"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func (s *Server) prepareLearningCheck(r *http.Request, body map[string]json.RawMessage, response *mistakev1.NotebookResponse) (*mistakev1.NotebookResponse, error) {
	var check struct {
		ID              string `json:"id"`
		MistakeID       string `json:"mistake_id"`
		Status          string `json:"status"`
		GenerationSetID string `json:"generation_set_id"`
	}
	if err := json.Unmarshal(response.Payload, &check); err != nil {
		return nil, status.Error(codes.Internal, "invalid check response")
	}
	if check.Status != "generating" || check.GenerationSetID != "" {
		return response, nil
	}
	if s.up.Practice == nil {
		return nil, status.Error(codes.Unavailable, "check generation service unavailable")
	}
	set, err := s.up.Practice.CreatePracticeSet(upstream.Context(r), &practicev1.CreatePracticeSetRequest{
		Source: practicev1.PracticeSource_MANUAL, MistakeIds: []string{check.MistakeID},
		PerMistake: 1, CheckRequestId: &check.ID,
	})
	if err != nil {
		return nil, err
	}
	body["generation_set_id"], _ = json.Marshal(set.SetId)
	raw, _ := json.Marshal(body)
	return s.up.Mistake.Notebook(upstream.Context(r), &mistakev1.NotebookRequest{
		Operation: "evidence.check.create", Payload: raw,
	})
}

func (s *Server) registerPriorityLearningRoutes() {
	for pattern, operation := range map[string]string{
		"GET /learning/papers":                      "paper.list",
		"POST /learning/papers":                     "paper.create",
		"GET /learning/papers/{id}":                 "paper.get",
		"PUT /learning/papers/{id}":                 "paper.update",
		"DELETE /learning/papers/{id}":              "paper.delete",
		"GET /learning/works":                       "work.list",
		"POST /learning/works":                      "work.create",
		"GET /learning/works/{id}":                  "work.get",
		"POST /learning/works/{id}/feedback":        "work.feedback",
		"POST /learning/works/{id}/review-requests": "work.review",
		"GET /learning/checks":                      "evidence.check.list",
		"POST /learning/checks":                     "evidence.check.create",
		"GET /learning/checks/{id}":                 "evidence.check.get",
		"POST /learning/checks/{id}/submit":         "evidence.check.submit",
		"POST /learning/checks/{id}/reveal":         "evidence.check.reveal",
		"GET /learning/materials":                   "evidence.material.list",
		"POST /learning/materials":                  "evidence.material.create",
		"GET /learning/materials/{id}":              "evidence.material.get",
		"PUT /learning/materials/{id}":              "evidence.material.update",
		"POST /learning/materials/{id}/complete":    "evidence.material.complete",
		"GET /mistakes/{id}/remediation":            "evidence.remediation",
		"GET /mistakes/{id}/evidence":               "evidence.summary",
	} {
		s.mux.HandleFunc(pattern, s.notebookEndpoint(operation))
	}
}
