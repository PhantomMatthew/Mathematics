package server

import (
	"encoding/json"
	"io"
	"net/http"
	"strconv"
	"unicode/utf8"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// Notebook endpoints are online-only and do not extend the offline sync entity set.
func (s *Server) registerNotebookRoutes() {
	for pattern, operation := range map[string]string{
		"GET /mistakes/{id}/learning-record":           "learning.get",
		"PUT /mistakes/{id}/learning-record":           "learning.put",
		"GET /mistakes/{id}/attempts":                  "attempt.list",
		"POST /mistakes/{id}/attempts":                 "attempt.create",
		"GET /mistakes/{id}/duplicates":                "duplicates.find",
		"POST /mistakes/{id}/merge":                    "duplicates.merge",
		"GET /notebooks":                               "notebook.list",
		"POST /notebooks":                              "notebook.create",
		"GET /notebooks/{id}":                          "notebook.get",
		"PUT /notebooks/{id}":                          "notebook.update",
		"DELETE /notebooks/{id}":                       "notebook.delete",
		"GET /notebooks/{id}/mistakes":                 "notebook.items",
		"PUT /notebooks/{id}/mistakes/{mistake_id}":    "notebook.add",
		"DELETE /notebooks/{id}/mistakes/{mistake_id}": "notebook.remove",
		"GET /recycle-bin/mistakes":                    "recycle.list",
		"POST /recycle-bin/mistakes/{id}/restore":      "recycle.restore",
	} {
		s.mux.HandleFunc(pattern, s.notebookEndpoint(operation))
	}
	s.mux.HandleFunc("GET /backups/notebook", s.handleNotebookBackupExport)
	s.mux.HandleFunc("POST /backups/notebook/restore", s.handleNotebookBackupRestore)
}

func (s *Server) notebookEndpoint(operation string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		body := map[string]json.RawMessage{}
		maxBytes := int64(1 << 20)
		if operation == "backup.restore" {
			maxBytes = 16 << 20
		}
		if r.Body != nil && r.Method != http.MethodGet {
			dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxBytes))
			err := dec.Decode(&body)
			if (err != nil && err != io.EOF) || body == nil {
				writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "expected a JSON object")
				return
			}
			if err == nil && dec.Decode(new(any)) != io.EOF {
				writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "one JSON object required")
				return
			}
		}
		// The attempt's public id is the client's idempotence UUID, not the path mistake id.
		if operation == "attempt.create" {
			if id, exists := body["id"]; exists {
				body["attempt_id"] = id
			}
		}
		if operation == "evidence.check.create" {
			delete(body, "generation_set_id")
		}
		for _, key := range []string{"id", "mistake_id", "task_id"} {
			if value := r.PathValue(key); value != "" {
				body[key], _ = json.Marshal(value)
			}
		}
		for key, values := range r.URL.Query() {
			if key != "limit" && key != "cursor" && key != "q" && key != "subject_id" && key != "days" && key != "level" {
				continue
			}
			if len(values) != 1 {
				writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "duplicate query parameter")
				return
			}
			value := values[0]
			switch key {
			case "limit", "subject_id":
				n, err := strconv.Atoi(value)
				if err != nil || n < 0 || (key == "limit" && (n < 1 || n > 200)) || n > 32767 {
					writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "invalid "+key)
					return
				}
				body[key], _ = json.Marshal(n)
			default:
				if ((key == "q" || key == "days" || key == "level") && utf8.RuneCountInString(value) > 100) || (key == "cursor" && len(value) > 100) {
					writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "invalid "+key)
					return
				}
				body[key], _ = json.Marshal(value)
			}
		}
		raw, _ := json.Marshal(body)
		resp, err := s.up.Mistake.Notebook(upstream.Context(r), &mistakev1.NotebookRequest{Operation: operation, Payload: raw})
		if err == nil && operation == "evidence.check.create" {
			resp, err = s.prepareLearningCheck(r, body, resp)
		}
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		if operation == "evidence.remediation" {
			s.remediationReviewedContent(r, resp)
		}
		writeJSON(w, http.StatusOK, json.RawMessage(resp.Payload))
	}
}
