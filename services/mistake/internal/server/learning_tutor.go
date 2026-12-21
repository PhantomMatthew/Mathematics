package server

import (
	"context"
	"encoding/json"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/learningai"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type learningTutorMessage struct {
	ID           string                `json:"id"`
	Role         string                `json:"role"`
	Text         string                `json:"text"`
	Kind         string                `json:"kind,omitempty"`
	Uncertainty  string                `json:"uncertainty,omitempty"`
	Citations    []learningai.Citation `json:"citations,omitempty"`
	Provenance   *learningAIProvenance `json:"provenance,omitempty"`
	RevealAnswer bool                  `json:"reveal_answer,omitempty"`
	PreviewToken string                `json:"preview_token,omitempty"`
	CreatedAt    time.Time             `json:"created_at"`
}

type learningAIFeedback struct {
	MessageID string    `json:"message_id,omitempty"`
	Kind      string    `json:"kind"`
	Text      string    `json:"text"`
	CreatedAt time.Time `json:"created_at"`
}

type learningTutorSession struct {
	ID              string                 `json:"id"`
	Sources         []learningai.Source    `json:"sources"`
	Messages        []learningTutorMessage `json:"messages"`
	Feedback        []learningAIFeedback   `json:"feedback"`
	Assisted        bool                   `json:"assisted"`
	MasteryEligible bool                   `json:"mastery_eligible"`
	OptIn           bool                   `json:"opt_in"`
	RouteID         string                 `json:"route_id,omitempty"`
	CreatedAt       time.Time              `json:"created_at"`
	ExpiresAt       time.Time              `json:"expires_at"`
}

func learningTutorRead(ctx context.Context, tx pgx.Tx, uid uuid.UUID, id string) (learningTutorSession, error) {
	var session learningTutorSession
	var raw []byte
	err := tx.QueryRow(ctx, `SELECT payload FROM learning_tutor_sessions
		WHERE id=$1 AND user_id=$2 AND expires_at>clock_timestamp() FOR UPDATE`, id, uid).Scan(&raw)
	if err != nil {
		return session, err
	}
	err = json.Unmarshal(raw, &session)
	return session, err
}

func learningAIEntityQuota(ctx context.Context, tx pgx.Tx, uid uuid.UUID, table string) error {
	var n int
	// Only compile-time table names from these two handlers reach this helper.
	if err := tx.QueryRow(ctx, `SELECT count(*) FROM `+table+` WHERE user_id=$1 AND expires_at>clock_timestamp()`, uid).Scan(&n); err != nil {
		return err
	}
	if n >= 100 {
		return status.Error(codes.ResourceExhausted, "at most 100 active assisted-learning records per feature")
	}
	return nil
}

func learningAIForget(ctx context.Context, tx pgx.Tx, uid uuid.UUID, table, purpose, id string) (json.RawMessage, error) {
	if id != "" {
		if _, err := priorityUUID(id); err != nil {
			return nil, err
		}
	}
	if _, err := tx.Exec(ctx, `DELETE FROM `+table+` WHERE user_id=$1 AND ($2='' OR id::text=$2)`, uid, id); err != nil {
		return nil, err
	}
	// Keep only non-content dedup/quota tombstones until retention expiry.
	if _, err := tx.Exec(ctx, `UPDATE learning_ai_requests SET response=NULL,state='failed'
		WHERE user_id=$1 AND purpose=$2 AND ($3='' OR entity_id::text=$3)`, uid, purpose, id); err != nil {
		return nil, err
	}
	return notebookValue(map[string]bool{"deleted": true}), nil
}

func (s *MistakeServer) learningTutor(ctx context.Context, tx pgx.Tx, uid uuid.UUID, op string, payload []byte, llm llmgatewayv1.LLMGatewayServiceClient) (json.RawMessage, error) {
	now := time.Now().UTC()
	if op == "models" {
		var req struct{}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		items, err := learningTutorModels(ctx, llm)
		if err != nil {
			return nil, err
		}
		return notebookValue(map[string]any{"items": items}), nil
	}
	if op == "list" {
		var req struct{}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		rows, err := tx.Query(ctx, `SELECT payload FROM learning_tutor_sessions
			WHERE user_id=$1 AND expires_at>clock_timestamp() ORDER BY created_at DESC,id LIMIT 100`, uid)
		if err != nil {
			return nil, err
		}
		var sessions []learningTutorSession
		for rows.Next() {
			var raw []byte
			var session learningTutorSession
			if err := rows.Scan(&raw); err != nil {
				rows.Close()
				return nil, err
			}
			if err := json.Unmarshal(raw, &session); err != nil {
				rows.Close()
				return nil, err
			}
			sessions = append(sessions, session)
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return nil, err
		}
		items := []any{}
		for _, session := range sessions {
			if err := learningAISources(ctx, tx, uid, session.Sources); err != nil {
				if learningAISourceUnavailable(err) {
					continue
				}
				return nil, err
			}
			citations := []learningai.Citation{}
			for _, source := range session.Sources {
				citations = append(citations, source.Citation)
			}
			items = append(items, map[string]any{"id": session.ID, "sources": citations,
				"turns": len(session.Messages) / 2, "created_at": session.CreatedAt, "expires_at": session.ExpiresAt,
				"route_id": session.RouteID, "assisted": true, "mastery_eligible": false})
		}
		return notebookValue(map[string]any{"items": items}), nil
	}
	if op == "delete-all" {
		var req struct{}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		return learningAIForget(ctx, tx, uid, "learning_tutor_sessions", learningai.TutorPurpose, "")
	}
	if op == "create" {
		var req struct {
			ID      string              `json:"id"`
			Sources []learningai.Source `json:"sources"`
			OptIn   bool                `json:"opt_in"`
			RouteID string              `json:"route_id"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(req.ID); err != nil {
			return nil, err
		}
		if !req.OptIn {
			return nil, status.Error(codes.FailedPrecondition, "AI tutoring requires explicit personal opt-in")
		}
		if err := learningAISources(ctx, tx, uid, req.Sources); err != nil {
			return nil, err
		}
		if req.RouteID != "" {
			models, err := learningTutorModels(ctx, llm)
			if err != nil {
				return nil, err
			}
			if _, ok := findLearningTutorModel(models, req.RouteID); !ok {
				return nil, notebookInvalid("unknown tutor route_id")
			}
		}
		old, err := learningTutorRead(ctx, tx, uid, req.ID)
		if err == nil {
			if learningAIHash(old.Sources) != learningAIHash(req.Sources) {
				return nil, priorityConflict()
			}
			return notebookValue(old), nil
		}
		if err != pgx.ErrNoRows {
			return nil, err
		}
		if err := learningAIEntityQuota(ctx, tx, uid, "learning_tutor_sessions"); err != nil {
			return nil, err
		}
		session := learningTutorSession{ID: req.ID, Sources: req.Sources, RouteID: req.RouteID,
			Messages: []learningTutorMessage{}, Feedback: []learningAIFeedback{},
			Assisted: true, MasteryEligible: false, OptIn: true, CreatedAt: now, ExpiresAt: now.AddDate(0, 0, 90)}
		if _, err := tx.Exec(ctx, `INSERT INTO learning_tutor_sessions(id,user_id,payload,expires_at) VALUES($1,$2,$3,$4)`,
			req.ID, uid, notebookValue(session), session.ExpiresAt); err != nil {
			return nil, err
		}
		return notebookValue(session), nil
	}
	if op == "get" || op == "delete" {
		var req struct {
			ID string `json:"id"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(req.ID); err != nil {
			return nil, err
		}
		if op == "delete" {
			return learningAIForget(ctx, tx, uid, "learning_tutor_sessions", learningai.TutorPurpose, req.ID)
		}
		session, err := learningTutorRead(ctx, tx, uid, req.ID)
		if err != nil {
			return nil, err
		}
		if err := learningAISources(ctx, tx, uid, session.Sources); err != nil {
			return nil, err
		}
		return notebookValue(session), nil
	}
	if op == "select-model" {
		var req struct {
			ID      string `json:"id"`
			RouteID string `json:"route_id"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(req.ID); err != nil {
			return nil, err
		}
		session, err := learningTutorRead(ctx, tx, uid, req.ID)
		if err != nil {
			return nil, err
		}
		if err := learningAISources(ctx, tx, uid, session.Sources); err != nil {
			return nil, err
		}
		models, err := learningTutorModels(ctx, llm)
		if err != nil {
			return nil, err
		}
		if _, ok := findLearningTutorModel(models, req.RouteID); !ok {
			return nil, notebookInvalid("unknown tutor route_id")
		}
		session.RouteID = req.RouteID
		return learningTutorSave(ctx, tx, uid, session)
	}
	if op == "feedback" {
		var req struct {
			ID        string `json:"id"`
			MessageID string `json:"message_id"`
			Kind      string `json:"kind"`
			Text      string `json:"text"`
		}
		if err := notebookDecode(payload, &req); err != nil {
			return nil, err
		}
		if _, err := priorityUUID(req.ID); err != nil {
			return nil, err
		}
		session, err := learningTutorRead(ctx, tx, uid, req.ID)
		if err != nil {
			return nil, err
		}
		if err := learningAISources(ctx, tx, uid, session.Sources); err != nil {
			return nil, err
		}
		found := false
		for _, m := range session.Messages {
			if m.ID == req.MessageID && m.Role == "assistant" {
				found = true
			}
		}
		if !found || (req.Kind != "flag" && req.Kind != "correction") ||
			strings.TrimSpace(req.Text) == "" || !learningai.Bounded(req.Text, 2000) {
			return nil, notebookInvalid("feedback needs a current assistant message, flag/correction kind, and 1..2000 characters")
		}
		if len(session.Feedback) >= 20 {
			return nil, status.Error(codes.ResourceExhausted, "session feedback limit reached")
		}
		session.Feedback = append(session.Feedback, learningAIFeedback{
			MessageID: req.MessageID, Kind: req.Kind, Text: req.Text, CreatedAt: now})
		return learningTutorSave(ctx, tx, uid, session)
	}
	if op != "preview" && op != "send" {
		return nil, notebookInvalid("unknown tutor operation")
	}
	var req struct {
		ID              string `json:"id"`
		Message         string `json:"message"`
		RevealAnswer    bool   `json:"reveal_answer"`
		RequestID       string `json:"request_id,omitempty"`
		PreviewToken    string `json:"preview_token,omitempty"`
		ExternalConsent bool   `json:"external_consent,omitempty"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	if _, err := priorityUUID(req.ID); err != nil {
		return nil, err
	}
	if strings.TrimSpace(req.Message) == "" || !learningai.Bounded(req.Message, 2000) {
		return nil, notebookInvalid("message must contain 1..2000 characters")
	}
	session, err := learningTutorRead(ctx, tx, uid, req.ID)
	if err != nil {
		return nil, err
	}
	if err := learningAISources(ctx, tx, uid, session.Sources); err != nil {
		return nil, err
	}
	if !session.OptIn {
		return nil, status.Error(codes.FailedPrecondition, "explicit tutoring opt-in required")
	}
	if op == "send" {
		for _, m := range session.Messages {
			if m.Role == "user" && m.ID == req.RequestID {
				if m.Text != req.Message || m.RevealAnswer != req.RevealAnswer ||
					m.PreviewToken != req.PreviewToken || !req.ExternalConsent {
					return nil, priorityConflict()
				}
				return notebookValue(session), nil
			}
		}
	}
	if len(session.Messages) >= 40 {
		return nil, status.Error(codes.ResourceExhausted, "20-turn tutoring limit reached; start another explicitly selected session")
	}
	models, err := learningTutorModels(ctx, llm)
	if err != nil {
		return nil, err
	}
	selectedModel, ok := findLearningTutorModel(models, session.RouteID)
	if !ok {
		return nil, status.Error(codes.FailedPrecondition, "selected tutor route is no longer configured; choose another model")
	}
	messages := learningTutorPrompt(session, req.Message, req.RevealAnswer)
	if err := learningAIContext(messages); err != nil {
		return nil, err
	}
	if op == "preview" {
		return learningAIPreviewRoute(messages, session.RouteID, &selectedModel), nil
	}
	var output learningai.TutorOutput
	completion, err := s.learningAIComplete(ctx, uid, req.ID, req.RequestID, learningai.TutorPurpose, session.RouteID,
		req.PreviewToken, req.ExternalConsent, messages, llm, func(raw []byte) error {
			var err error
			output, err = learningai.ParseTutor(raw, session.Sources, req.RevealAnswer)
			return err
		})
	if err != nil {
		return nil, err
	}
	if err := learningAIMarkAssistance(ctx, tx, uid, session.Sources); err != nil {
		return nil, err
	}
	session.Messages = append(session.Messages,
		learningTutorMessage{ID: req.RequestID, Role: "user", Text: req.Message,
			RevealAnswer: req.RevealAnswer, PreviewToken: req.PreviewToken, CreatedAt: now},
		learningTutorMessage{ID: req.RequestID, Role: "assistant", Text: output.Text,
			Kind: output.Kind, Uncertainty: output.Uncertainty, Citations: output.Citations,
			Provenance: &completion.Provenance, CreatedAt: now})
	return learningTutorSave(ctx, tx, uid, session)
}

func learningTutorPrompt(session learningTutorSession, message string, reveal bool) []learningai.Message {
	// Four prior turns, represented as untrusted history data, keep context
	// bounded without giving stored assistant output system-level authority.
	start := len(session.Messages) - 8
	if start < 0 {
		start = 0
	}
	type historyMessage struct {
		Role string `json:"role"`
		Text string `json:"text"`
	}
	history := []historyMessage{}
	for _, m := range session.Messages[start:] {
		history = append(history, historyMessage{Role: m.Role, Text: m.Text})
	}
	var data json.RawMessage
	for {
		data = notebookValue(map[string]any{
			"sources": session.Sources, "history": history, "message": message,
			"reveal_answer": reveal, "assisted": true, "mastery_eligible": false,
		})
		if (len(data) <= 65536 && learningai.Bounded(string(data), 22000)) || len(history) == 0 {
			break
		}
		history = history[2:]
	}
	return []learningai.Message{{Role: "system", Content: learningai.TutorSystem}, {Role: "user", Content: string(data)}}
}

func learningTutorSave(ctx context.Context, tx pgx.Tx, uid uuid.UUID, session learningTutorSession) (json.RawMessage, error) {
	raw := notebookValue(session)
	_, err := tx.Exec(ctx, `UPDATE learning_tutor_sessions SET payload=$3,updated_at=clock_timestamp()
		WHERE id=$1 AND user_id=$2`, session.ID, uid, raw)
	return raw, err
}

func learningAISourceUnavailable(err error) bool {
	return err == pgx.ErrNoRows || status.Code(err) == codes.NotFound ||
		status.Code(err) == codes.PermissionDenied || status.Code(err) == codes.InvalidArgument
}
