package server

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"time"

	"github.com/google/uuid"
	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/types/known/timestamppb"
)

func (s *Server) familyResult(w http.ResponseWriter, r *http.Request, ticket familyActionTicket, resource string, result any, operationErr error) {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
	defer cancel()
	err := s.finishFamilyAction(r.WithContext(ctx), ticket, operationErr == nil, resource)
	if operationErr != nil {
		writeRPCError(w, r, operationErr)
		return
	}
	if err != nil {
		writeError(w, r, http.StatusServiceUnavailable, "FAMILY_AUDIT_PENDING", "Action may have succeeded; retry with the same request ID to confirm its audit record.")
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, result)
}

func (s *Server) handleFamilySummary(w http.ResponseWriter, r *http.Request) {
	child, err := familyChildID(r)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	ticket, err := s.beginFamilyAction(r, uuid.NewString(), child, "read_summary", map[string]any{})
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	if s.up.Stats == nil || s.up.Mistake == nil {
		s.familyResult(w, r, ticket, "", nil, status.Error(codes.Unavailable, "learning summary service unavailable"))
		return
	}
	overview, err := s.up.Stats.GetOverview(s.familyChildContext(r, "stats", child), &statsv1.GetOverviewRequest{})
	if err != nil {
		s.familyResult(w, r, ticket, "", nil, err)
		return
	}
	report, err := s.up.Mistake.Notebook(s.familyChildContext(r, "mistake", child), &mistakev1.NotebookRequest{
		Operation: "study.report", Payload: []byte(`{"days":30}`),
	})
	if err != nil {
		s.familyResult(w, r, ticket, "", nil, err)
		return
	}
	s.familyResult(w, r, ticket, "", map[string]any{"child_id": child, "actor": "parent",
		"overview": pjRaw(overview), "report": json.RawMessage(report.Payload)}, nil)
}

func (s *Server) handleFamilyPlans(w http.ResponseWriter, r *http.Request) {
	child, err := familyChildID(r)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	ticketID := uuid.NewString()
	body, ok := familyBody(w, r)
	if !ok {
		return
	}
	operation, resourceID := "study.plan.list", ""
	if r.Method == http.MethodPost {
		allowed := map[string]bool{"id": true, "name": true, "exam_date": true, "time_zone": true,
			"subject_id": true, "minutes_per_day": true, "estimated_minutes_per_question": true, "notebook_id": true, "kp_ids": true}
		for key := range body {
			if !allowed[key] {
				writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "unsupported family plan field")
				return
			}
		}
		var id string
		if err := json.Unmarshal(body["id"], &id); err != nil {
			writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "a stable plan UUID is required")
			return
		}
		parsed, err := uuid.Parse(id)
		if err != nil || parsed == uuid.Nil {
			writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "a stable plan UUID is required")
			return
		}
		ticketID, resourceID, operation = parsed.String(), parsed.String(), "study.plan.create"
		body["id"], _ = json.Marshal(resourceID)
	}
	ticket, err := s.beginFamilyAction(r, ticketID, child, "manage_plans", body)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	if s.up.Mistake == nil {
		s.familyResult(w, r, ticket, resourceID, nil, status.Error(codes.Unavailable, "learning plan service unavailable"))
		return
	}
	raw, _ := json.Marshal(body)
	response, err := s.up.Mistake.Notebook(s.familyChildContext(r, "mistake", child), &mistakev1.NotebookRequest{
		Operation: operation, Payload: raw,
	})
	if err != nil {
		s.familyResult(w, r, ticket, resourceID, nil, err)
		return
	}
	s.familyResult(w, r, ticket, resourceID, json.RawMessage(response.Payload), nil)
}

type familyCaptureInput struct {
	ID              string          `json:"id"`
	SourceMistakeID string          `json:"source_mistake_id,omitempty"`
	SubjectID       int32           `json:"subject_id,omitempty"`
	Content         json.RawMessage `json:"content,omitempty"`
	KpIDs           []int64         `json:"kp_ids,omitempty"`
}

func (s *Server) handleFamilyCapture(w http.ResponseWriter, r *http.Request) {
	body, ok := familyBody(w, r)
	if !ok {
		return
	}
	raw, _ := json.Marshal(body)
	var req familyCaptureInput
	if err := familyDecode(raw, &req); err != nil {
		writeRPCError(w, r, err)
		return
	}
	id, err := uuid.Parse(req.ID)
	if err != nil || id == uuid.Nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "a stable mistake UUID is required")
		return
	}
	req.ID = id.String()
	if (req.SourceMistakeID == "" && len(req.Content) == 0) || (req.SourceMistakeID != "" && (len(req.Content) > 0 || req.SubjectID != 0 || len(req.KpIDs) > 0)) {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", "provide manual content or an owned source mistake, not both")
		return
	}
	child, err := familyChildID(r)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	ticket, err := s.beginFamilyAction(r, req.ID, child, "assist_capture", req)
	if err != nil {
		writeRPCError(w, r, err)
		return
	}
	if s.up.Mistake == nil {
		s.familyResult(w, r, ticket, "", nil, status.Error(codes.Unavailable, "mistake service unavailable"))
		return
	}
	result := map[string]any{"id": req.ID, "mistake_id": req.ID, "child_id": child,
		"source": "PARENT_ASSISTED", "assisted": true, "independent": false}
	if ticket.Status == "succeeded" {
		s.familyResult(w, r, ticket, req.ID, result, nil)
		return
	}
	var content *commonv1.ProblemContent
	if req.SourceMistakeID != "" {
		parsed, err := uuid.Parse(req.SourceMistakeID)
		if err != nil || parsed == uuid.Nil {
			s.familyResult(w, r, ticket, "", nil, status.Error(codes.InvalidArgument, "invalid source mistake UUID"))
			return
		}
		source, err := s.up.Mistake.GetMistake(upstream.Context(r), &mistakev1.GetMistakeRequest{Id: parsed.String()})
		if err != nil {
			s.familyResult(w, r, ticket, "", nil, err)
			return
		}
		req.SubjectID, req.KpIDs = source.SubjectId, source.KpIds
		if source.Content != nil {
			content = proto.Clone(source.Content).(*commonv1.ProblemContent)
			content.MyAnswer, content.NoteImages = "", nil
		}
	} else {
		content = &commonv1.ProblemContent{}
		if err := pjUnmarshal(req.Content, content); err != nil {
			s.familyResult(w, r, ticket, "", nil, status.Error(codes.InvalidArgument, "invalid question content"))
			return
		}
	}
	if req.SubjectID < 1 || req.SubjectID > 32767 || len(req.KpIDs) > 100 || content == nil {
		s.familyResult(w, r, ticket, "", nil, status.Error(codes.InvalidArgument, "invalid subject, knowledge points or content"))
		return
	}
	if strings.TrimSpace(content.StemText) == "" && strings.TrimSpace(content.StemLatex) == "" && len(content.Images) == 0 {
		s.familyResult(w, r, ticket, "", nil, status.Error(codes.InvalidArgument, "question text or an image is required"))
		return
	}
	if err := s.copyFamilyImages(r, child, content); err != nil {
		s.familyResult(w, r, ticket, "", nil, err)
		return
	}
	payload, _ := json.Marshal(map[string]any{"subject_id": req.SubjectID, "content": pjRaw(content),
		"kp_ids": req.KpIDs, "tag_ids": []string{}, "source": "PARENT_ASSISTED"})
	reply, err := s.up.Mistake.SyncPush(s.familyChildContext(r, "mistake", child), &mistakev1.SyncPushRequest{
		Mutations: []*mistakev1.Mutation{{MutationId: req.ID, EntityType: "mistake", EntityId: req.ID,
			Op: "create", BaseSeq: 0, ClientUpdatedAt: timestamppb.Now(), Payload: payload}},
	})
	if err == nil {
		if len(reply.Results) != 1 || (reply.Results[0].Status != "applied" && reply.Results[0].Status != "duplicate") {
			err = status.Error(codes.AlreadyExists, "family mistake could not be created without replacing an existing record")
		} else if reply.Results[0].Status == "duplicate" {
			existing, getErr := s.up.Mistake.GetMistake(s.familyChildContext(r, "mistake", child), &mistakev1.GetMistakeRequest{Id: req.ID})
			if getErr != nil {
				err = getErr
			} else if existing.Source != "PARENT_ASSISTED" {
				err = status.Error(codes.AlreadyExists, "existing record was not created by this family workflow")
			}
		}
	}
	s.familyResult(w, r, ticket, req.ID, result, err)
}
