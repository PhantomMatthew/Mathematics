package server

import (
	"encoding/json"
	"net/http"
	"strconv"

	"github.com/google/uuid"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func onlineBody(w http.ResponseWriter, r *http.Request) (map[string]json.RawMessage, bool) {
	body, ok := familyBody(w, r)
	if !ok {
		return nil, false
	}
	if id := r.PathValue("id"); id != "" {
		body["id"], _ = json.Marshal(id)
	}
	numeric := map[string]bool{"kp_id": true, "curriculum_id": true, "minutes": true, "days": true, "subject_id": true, "limit": true, "before_revision": true, "track_id": true, "tag_id": true, "year": true}
	text := map[string]bool{"date": true, "time_zone": true, "scope": true, "stage": true, "cursor": true, "kind": true, "level": true, "view": true, "facet": true}
	for key, values := range r.URL.Query() {
		if key == "reveal" && len(values) == 1 && (values[0] == "true" || values[0] == "false") {
			body[key] = json.RawMessage(values[0])
			continue
		}
		if len(values) != 1 || !numeric[key] && !text[key] || len(values[0]) > 200 {
			writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "invalid query field")
			return nil, false
		}
		if numeric[key] {
			value, err := strconv.ParseInt(values[0], 10, 64)
			if err != nil || value < 0 || value == 0 && (key == "limit" || key == "minutes" || key == "days" || key == "before_revision") {
				writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "invalid numeric query field")
				return nil, false
			}
			body[key], _ = json.Marshal(value)
		} else {
			body[key], _ = json.Marshal(values[0])
		}
	}
	return body, true
}

func (s *Server) registerLearningCoordinationRoutes() {
	for pattern, operation := range map[string]string{
		"GET /learning/tutor/models":                        "learning.tutor.models",
		"GET /learning/tutor/sessions":                      "learning.tutor.list",
		"POST /learning/tutor/sessions":                     "learning.tutor.create",
		"DELETE /learning/tutor/sessions":                   "learning.tutor.delete-all",
		"GET /learning/tutor/sessions/{id}":                 "learning.tutor.get",
		"DELETE /learning/tutor/sessions/{id}":              "learning.tutor.delete",
		"PUT /learning/tutor/sessions/{id}/model":           "learning.tutor.select-model",
		"POST /learning/tutor/sessions/{id}/preview":        "learning.tutor.preview",
		"POST /learning/tutor/sessions/{id}/messages":       "learning.tutor.send",
		"POST /learning/tutor/sessions/{id}/feedback":       "learning.tutor.feedback",
		"POST /learning/mnemonics/preview":                  "learning.mnemonic.preview",
		"POST /learning/mnemonics/generate":                 "learning.mnemonic.generate",
		"POST /learning/mnemonics/recalls":                  "learning.mnemonic.recall",
		"GET /learning/mnemonics/recalls/summary":           "learning.mnemonic.recall.summary",
		"GET /learning/assessments":                         "learning.assessment.list",
		"POST /learning/assessments":                        "learning.assessment.create",
		"DELETE /learning/assessments":                      "learning.assessment.delete-all",
		"GET /learning/assessments/{id}":                    "learning.assessment.get",
		"DELETE /learning/assessments/{id}":                 "learning.assessment.delete",
		"POST /learning/assessments/{id}/preview":           "learning.assessment.preview",
		"POST /learning/assessments/{id}/transcription":     "learning.assessment.transcription",
		"POST /learning/assessments/{id}/rubric":            "learning.assessment.rubric",
		"POST /learning/assessments/{id}/grade":             "learning.assessment.grade",
		"POST /learning/assessments/{id}/feedback":          "learning.assessment.feedback",
		"POST /learning/assessments/{id}/finalize":          "learning.assessment.finalize",
		"GET /learning/sessions/current":                    "learning.session.current",
		"POST /learning/sessions":                           "learning.session.start",
		"GET /learning/sessions/{id}":                       "learning.session.get",
		"POST /learning/sessions/{id}/heartbeat":            "learning.session.heartbeat",
		"POST /learning/sessions/{id}/commands":             "learning.session.command",
		"DELETE /learning/sessions/data":                    "learning.session.delete",
		"GET /learning/analytics/preferences":               "learning.analytics.preferences.get",
		"POST /learning/analytics/events":                   "learning.analytics.events.record",
		"GET /learning/analytics/events":                    "learning.analytics.events.list",
		"PUT /learning/analytics/preferences":               "learning.analytics.preferences.update",
		"GET /learning/analytics":                           "learning.analytics.get",
		"DELETE /learning/analytics/data":                   "learning.analytics.delete",
		"GET /learning/analytics/recommendations/feedback":  "learning.analytics.feedback.list",
		"POST /learning/analytics/recommendations/feedback": "learning.analytics.feedback",
		"GET /learning/reports/subscription":                "learning.report.subscription.get",
		"PUT /learning/reports/subscription":                "learning.report.subscription.update",
		"GET /learning/reports":                             "learning.report.list",
		"GET /learning/reports/{id}":                        "learning.report.get",
		"GET /learning/daily":                               "learning.daily.get",
		"GET /learning/progress":                            "learning.progress.get",
		"GET /learning/diagnosis":                           "learning.diagnosis.get",
		"GET /learning/plan-proposals":                      "learning.plan-proposal.list",
		"POST /learning/plan-proposals":                     "learning.plan-proposal.create",
		"POST /learning/plan-proposals/{id}/respond":        "learning.plan-proposal.respond",
		"GET /learning/teacher-shares":                      "learning.teacher-share.list",
		"POST /learning/teacher-shares":                     "learning.teacher-share.create",
		"DELETE /learning/teacher-shares/{id}":              "learning.teacher-share.revoke",
		"GET /learning/teacher-reviews":                     "learning.teacher-review.list",
		"GET /learning/teacher-reviews/{id}":                "learning.teacher-review.get",
		"POST /learning/teacher-reviews/{id}/feedback":      "learning.teacher-review.submit",
	} {
		s.mux.HandleFunc(pattern, s.learningCoordinationEndpoint(operation))
	}
	for pattern, action := range map[string][2]string{
		"GET /family/children/{child_id}/progress":         {"read_progress", "learning.progress.get"},
		"GET /family/children/{child_id}/diagnosis":        {"read_progress", "learning.diagnosis.get"},
		"GET /family/children/{child_id}/feedback":         {"read_feedback", "learning.feedback.list"},
		"GET /family/children/{child_id}/plan-proposals":   {"manage_plans", "learning.plan-proposal.list"},
		"POST /family/children/{child_id}/plan-proposals":  {"manage_plans", "learning.plan-proposal.create"},
		"POST /family/children/{child_id}/companion-works": {"companion_work", "learning.companion.create"},
	} {
		s.mux.HandleFunc(pattern, s.familyLearningEndpoint(action[0], action[1]))
	}
	for pattern, operation := range map[string]string{
		"GET /knowledge/content":                        "content.list",
		"POST /knowledge/content":                       "content.create",
		"GET /knowledge/content/{id}":                   "content.get",
		"PUT /knowledge/content/{id}":                   "content.update",
		"POST /knowledge/content/{id}/submit":           "content.submit",
		"POST /knowledge/content/{id}/review":           "content.review",
		"POST /knowledge/content/{id}/publish":          "content.publish",
		"POST /knowledge/content/{id}/rollback":         "content.rollback",
		"POST /knowledge/content/{id}/withdraw":         "content.withdraw",
		"GET /knowledge/content/{id}/history":           "content.history",
		"GET /knowledge/coverage":                       "content.coverage",
		"POST /knowledge/content/issues":                "content.issue.create",
		"GET /knowledge/content/issues":                 "content.issue.list",
		"PUT /knowledge/content/issues/{id}":            "content.issue.update",
		"POST /knowledge/content/reviewers":             "content.reviewer.grant",
		"GET /knowledge/content/reviewers":              "content.reviewer.list",
		"POST /knowledge/content/reviewers/{id}/revoke": "content.reviewer.revoke",
	} {
		s.mux.HandleFunc(pattern, s.contentEndpoint(operation))
	}
	for pattern, operation := range map[string]string{
		"POST /auth/learner/handoff/preview": "handoff.preview",
		"POST /auth/learner/handoff/accept":  "handoff.accept",
		"POST /auth/learner/login":           "login",
		"POST /auth/learner/recovery":        "recovery.recover",
	} {
		s.mux.HandleFunc(pattern, s.learnerAuthEndpoint(operation))
	}
}

func (s *Server) learningCoordinationEndpoint(operation string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		if _, err := s.callerUserID(r); err != nil {
			writeRPCError(w, r, status.Error(codes.Unauthenticated, "login required"))
			return
		}
		body, ok := onlineBody(w, r)
		if !ok {
			return
		}
		if s.up == nil || s.up.Mistake == nil {
			writeRPCError(w, r, status.Error(codes.Unavailable, "learning service unavailable"))
			return
		}
		raw, _ := json.Marshal(body)
		response, err := s.up.Mistake.Notebook(upstream.Context(r), &mistakev1.NotebookRequest{Operation: operation, Payload: raw})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		writeJSON(w, http.StatusOK, json.RawMessage(response.Payload))
	}
}

func (s *Server) familyLearningEndpoint(scope, operation string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		child, err := familyChildID(r)
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		body, ok := onlineBody(w, r)
		if !ok {
			return
		}
		id := uuid.NewString()
		if r.Method == http.MethodPost {
			var value string
			if json.Unmarshal(body["id"], &value) != nil {
				writeRPCError(w, r, status.Error(codes.InvalidArgument, "stable request UUID required"))
				return
			}
			parsed, err := uuid.Parse(value)
			if err != nil || parsed == uuid.Nil {
				writeRPCError(w, r, status.Error(codes.InvalidArgument, "stable request UUID required"))
				return
			}
			id = parsed.String()
			body["id"], _ = json.Marshal(id)
		}
		ticket, err := s.beginFamilyAction(r, id, child, scope, map[string]any{"operation": operation, "payload": body})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		if s.up.Mistake == nil {
			s.familyResult(w, r, ticket, "", nil, status.Error(codes.Unavailable, "learning service unavailable"))
			return
		}
		raw, _ := json.Marshal(body)
		response, err := s.up.Mistake.Notebook(s.familyChildContext(r, "mistake", child),
			&mistakev1.NotebookRequest{Operation: operation, Payload: raw})
		resource := ""
		if r.Method == http.MethodPost {
			resource = id
		}
		if err != nil {
			s.familyResult(w, r, ticket, resource, nil, err)
			return
		}
		s.familyResult(w, r, ticket, resource, json.RawMessage(response.Payload), nil)
	}
}

func (s *Server) contentEndpoint(operation string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		if _, err := s.callerUserID(r); err != nil {
			writeRPCError(w, r, status.Error(codes.Unauthenticated, "login required"))
			return
		}
		body, ok := onlineBody(w, r)
		if !ok {
			return
		}
		if s.up == nil || s.up.Knowledge == nil {
			writeRPCError(w, r, status.Error(codes.Unavailable, "content service unavailable"))
			return
		}
		raw, _ := json.Marshal(body)
		response, err := s.up.Knowledge.Content(upstream.Context(r), &knowledgev1.ContentRequest{Operation: operation, Payload: raw})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		writeJSON(w, http.StatusOK, json.RawMessage(response.Payload))
	}
}

func (s *Server) learnerAuthEndpoint(operation string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		body, ok := familyBody(w, r)
		if !ok {
			return
		}
		if s.up == nil || s.up.User == nil {
			writeRPCError(w, r, status.Error(codes.Unavailable, "learner authentication unavailable"))
			return
		}
		raw, _ := json.Marshal(body)
		response, err := s.up.User.LearnerAuth(upstream.Context(r), &userv1.FamilyRequest{Operation: operation, Payload: raw})
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		writeJSON(w, http.StatusOK, json.RawMessage(response.Payload))
	}
}
