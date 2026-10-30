package server

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"strconv"

	"github.com/google/uuid"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

func (s *Server) registerFamilyRoutes() {
	for pattern, operation := range map[string]string{
		"GET /family/profile":                                  "profile.get",
		"PUT /family/profile":                                  "profile.enable",
		"GET /family/children":                                 "child.list",
		"POST /family/children":                                "child.create",
		"GET /family/invitations":                              "invitation.list",
		"POST /family/invitations":                             "invitation.create",
		"DELETE /family/invitations/{id}":                      "invitation.revoke",
		"POST /family/invitations/preview":                     "invitation.preview",
		"POST /family/invitations/accept":                      "invitation.accept",
		"GET /family/relationships":                            "relationship.list",
		"PUT /family/relationships/{id}":                       "relationship.update",
		"DELETE /family/relationships/{id}":                    "relationship.revoke",
		"GET /family/audit":                                    "action.list",
		"POST /family/handoffs":                                "handoff.create",
		"DELETE /family/handoffs/{id}":                         "handoff.revoke",
		"POST /family/credentials/change":                      "credential.change",
		"GET /family/disputes":                                 "dispute.list",
		"POST /family/disputes":                                "dispute.create",
		"GET /family/recovery":                                 "recovery.status",
		"POST /family/recovery-codes":                          "recovery.generate",
		"POST /family/recovery-codes/revoke":                   "recovery.revoke",
		"GET /family/cases/capabilities":                       "case.capabilities",
		"GET /family/cases":                                    "case.list",
		"POST /family/cases":                                   "case.create",
		"GET /family/cases/{id}":                               "case.get",
		"POST /family/cases/{id}/information":                  "case.submit_info",
		"POST /family/cases/{id}/appeals":                      "case.appeal",
		"GET /family/operator/cases":                           "case.operator.list",
		"POST /family/operator/cases/{id}/accept":              "case.operator.accept",
		"POST /family/operator/cases/{id}/request-information": "case.operator.request_info",
		"POST /family/operator/cases/{id}/decision":            "case.operator.decide",
	} {
		s.mux.HandleFunc(pattern, s.familyEndpoint(operation))
	}
	s.mux.HandleFunc("GET /family/children/{child_id}/summary", s.handleFamilySummary)
	s.mux.HandleFunc("GET /family/children/{child_id}/plans", s.handleFamilyPlans)
	s.mux.HandleFunc("POST /family/children/{child_id}/plans", s.handleFamilyPlans)
	s.mux.HandleFunc("POST /family/children/{child_id}/mistakes", s.handleFamilyCapture)
}

func familyBody(w http.ResponseWriter, r *http.Request) (map[string]json.RawMessage, bool) {
	body := map[string]json.RawMessage{}
	if r.Method == http.MethodGet || r.Method == http.MethodDelete {
		return body, true
	}
	if r.Body == nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "expected a JSON object")
		return nil, false
	}
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20))
	if err := dec.Decode(&body); err != nil || body == nil || dec.Decode(new(any)) != io.EOF {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "expected one bounded JSON object")
		return nil, false
	}
	return body, true
}

func (s *Server) familyCall(r *http.Request, operation string, body any) (json.RawMessage, error) {
	if s.up == nil || s.up.User == nil {
		return nil, status.Error(codes.Unavailable, "family service unavailable")
	}
	raw, err := json.Marshal(body)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid family request")
	}
	response, err := s.up.User.Family(upstream.Context(r), &userv1.FamilyRequest{Operation: operation, Payload: raw})
	if err != nil {
		return nil, err
	}
	return json.RawMessage(response.Payload), nil
}

func (s *Server) familyEndpoint(operation string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if _, err := s.callerUserID(r); err != nil {
			writeError(w, r, http.StatusUnauthorized, "UNAUTHORIZED", "需要登录")
			return
		}
		body, ok := familyBody(w, r)
		if !ok {
			return
		}
		if id := r.PathValue("id"); id != "" {
			body["id"], _ = json.Marshal(id)
		}
		for _, key := range []string{"limit", "cursor"} {
			if values, exists := r.URL.Query()[key]; exists {
				if len(values) != 1 {
					writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "duplicate query parameter")
					return
				}
				if key == "limit" {
					n, err := strconv.Atoi(values[0])
					if err != nil || n < 1 || n > 100 {
						writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "limit must be 1..100")
						return
					}
					body[key], _ = json.Marshal(n)
				} else {
					body[key], _ = json.Marshal(values[0])
				}
			}
			if operation == "action.list" {
				if values, exists := r.URL.Query()["child_id"]; exists {
					if len(values) != 1 {
						writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "duplicate child_id")
						return
					}
					id, err := uuid.Parse(values[0])
					if err != nil || id == uuid.Nil {
						writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "invalid child UUID")
						return
					}
					body["child_id"], _ = json.Marshal(id.String())
				}
			}
		}
		response, err := s.familyCall(r, operation, body)
		if err != nil {
			writeRPCError(w, r, err)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		writeJSON(w, http.StatusOK, response)
	}
}

func familyHash(raw []byte) (string, error) {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var value any
	if err := dec.Decode(&value); err != nil {
		return "", err
	}
	canonical, err := json.Marshal(value)
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256(canonical)
	return hex.EncodeToString(sum[:]), nil
}

type familyActionTicket struct {
	ID      string `json:"id"`
	Attempt int    `json:"attempt"`
	Status  string `json:"status"`
}

func (s *Server) beginFamilyAction(r *http.Request, id, childID, action string, body any) (familyActionTicket, error) {
	var ticket familyActionTicket
	if _, err := uuid.Parse(childID); err != nil {
		return ticket, status.Error(codes.InvalidArgument, "invalid child id")
	}
	if _, err := s.callerUserID(r); err != nil {
		return ticket, status.Error(codes.Unauthenticated, "parent authentication required")
	}
	raw, err := json.Marshal(body)
	if err != nil {
		return ticket, status.Error(codes.InvalidArgument, "invalid family action")
	}
	hash, err := familyHash(raw)
	if err != nil {
		return ticket, status.Error(codes.InvalidArgument, "invalid family action")
	}
	response, err := s.familyCall(r, "action.begin", map[string]any{
		"id": id, "child_id": childID, "action": action, "payload_hash": hash,
	})
	if err != nil {
		return ticket, err
	}
	if json.Unmarshal(response, &ticket) != nil || ticket.ID != id || ticket.Attempt < 1 ||
		(ticket.Status != "pending" && ticket.Status != "succeeded") {
		return ticket, status.Error(codes.Unavailable, "invalid family authorization acknowledgement")
	}
	return ticket, nil
}

func (s *Server) finishFamilyAction(r *http.Request, ticket familyActionTicket, success bool, resourceID string) error {
	result := "failed"
	if success {
		result = "succeeded"
	}
	body := map[string]any{"id": ticket.ID, "attempt": ticket.Attempt, "status": result}
	if resourceID != "" {
		body["resource_id"] = resourceID
	}
	_, err := s.familyCall(r, "action.finish", body)
	return err
}

func (s *Server) familyChildContext(r *http.Request, service, child string) context.Context {
	id, _ := uuid.Parse(child)
	// Deliberately do not retain the parent's outgoing Authorization metadata.
	ctx := metadata.NewOutgoingContext(r.Context(), metadata.MD{})
	if parent, err := s.callerUserID(r); err == nil {
		ctx = metadata.AppendToOutgoingContext(ctx, "x-family-actor-id", parent)
	}
	return s.authMgr.AppendInternalCall(ctx, "gateway-family", service, id)
}

func familyChildID(r *http.Request) (string, error) {
	id, err := uuid.Parse(r.PathValue("child_id"))
	if err != nil || id == uuid.Nil {
		return "", status.Error(codes.InvalidArgument, "invalid child UUID")
	}
	return id.String(), nil
}
