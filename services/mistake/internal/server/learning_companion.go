package server

import (
	"context"
	"encoding/json"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func learningCompanion(ctx context.Context, tx pgx.Tx, uid uuid.UUID, payload []byte) (json.RawMessage, error) {
	actor, delegated, err := coordinationActor(ctx, uid)
	if err != nil {
		return nil, err
	}
	if !delegated {
		return nil, status.Error(codes.PermissionDenied, "delegated companion_work permission required")
	}
	var active bool
	if err := tx.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM users WHERE id=$1 AND deleted_at IS NULL)`, actor).Scan(&active); err != nil {
		return nil, err
	}
	if !active {
		return nil, status.Error(codes.PermissionDenied, "active parent required")
	}
	var req struct {
		ID                  string         `json:"id"`
		MistakeID           string         `json:"mistake_id,omitempty"`
		PaperID             string         `json:"paper_id,omitempty"`
		QuestionID          string         `json:"question_id,omitempty"`
		Answer              string         `json:"answer"`
		Status              string         `json:"status"`
		Confidence          *int           `json:"confidence,omitempty"`
		DurationSeconds     int            `json:"duration_seconds,omitempty"`
		Steps               []priorityStep `json:"steps,omitempty"`
		Assistance          string         `json:"assistance"`
		LearnerParticipated bool           `json:"learner_participated"`
	}
	if err := notebookDecode(payload, &req); err != nil {
		return nil, err
	}
	if !req.LearnerParticipated {
		return nil, notebookInvalid("learner participation required")
	}
	switch req.Assistance {
	case "none", "reading", "hint", "worked_example", "dictated":
	default:
		return nil, notebookInvalid("invalid assistance")
	}
	confidence := 0
	if req.Confidence != nil {
		confidence = *req.Confidence
	}
	w := priorityWorkInput{ID: req.ID, MistakeID: req.MistakeID, PaperID: req.PaperID, QuestionID: req.QuestionID, Answer: req.Answer, Status: req.Status,
		Confidence: confidence, DurationSeconds: req.DurationSeconds, Steps: req.Steps, Independent: false, HintsUsed: req.Assistance != "none"}
	if err := w.validate(uid); err != nil {
		return nil, err
	}
	// Fingerprint normalized work so omitted empty steps is a stable retry.
	hash := priorityHash(struct {
		Work               priorityWorkInput
		Actor              uuid.UUID
		Assistance         string
		ConfidenceReported bool
	}{w, actor, req.Assistance, req.Confidence != nil})
	var oldHash string
	err = tx.QueryRow(ctx, `SELECT payload->>'create_hash' FROM learning_coordination WHERE id=$1 AND user_id=$2 AND kind='companion'`, req.ID, uid).Scan(&oldHash)
	if err == nil {
		if oldHash != hash {
			return nil, priorityConflict()
		}
		return coordinationView(ctx, tx, uid, "companion", req.ID)
	}
	if err != pgx.ErrNoRows {
		return nil, err
	}
	if err := priorityWorkReferences(ctx, tx, uid, w, false); err != nil {
		return nil, err
	}
	if err := coordinationQuota(ctx, tx, uid, "companion"); err != nil {
		return nil, err
	}
	work := priorityWork{priorityWorkInput: w, Feedback: []priorityFeedback{}, ReviewRequests: []priorityReview{}}
	if _, err := tx.Exec(ctx, `INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'work',$3)`, req.ID, uid, notebookValue(work)); err != nil {
		return nil, err
	}
	receipt := map[string]any{"work_id": req.ID, "learner_id": uid, "operator_id": actor, "assistance": req.Assistance,
		"learner_participated": true, "independent": false, "eligible": false, "evidence_basis": "parent_assisted_report", "create_hash": hash,
		"confidence_reported": req.Confidence != nil, "reported_confidence": req.Confidence}
	if _, err := tx.Exec(ctx, `INSERT INTO learning_coordination(id,user_id,kind,actor_id,work_id,payload)
		VALUES($1,$2,'companion',$3,$1,$4)`, req.ID, uid, actor, notebookValue(receipt)); err != nil {
		return nil, err
	}
	return coordinationView(ctx, tx, uid, "companion", req.ID)
}
