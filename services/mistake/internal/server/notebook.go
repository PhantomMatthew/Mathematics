package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

const notebookPayloadLimit = 3 << 20 // Below the default gRPC 4 MiB message limit.

type notebookQuery struct {
	ID        string `json:"id,omitempty"`
	MistakeID string `json:"mistake_id,omitempty"`
	Limit     int    `json:"limit,omitempty"`
	Cursor    string `json:"cursor,omitempty"`
	Q         string `json:"q,omitempty"`
	SubjectID int16  `json:"subject_id,omitempty"`
}

func notebookInvalid(message string) error {
	return status.Error(codes.InvalidArgument, "VALIDATION_FAILED: "+message)
}

func notebookDecode(raw []byte, dst any) error {
	if len(raw) == 0 {
		raw = []byte("{}")
	}
	if len(raw) > notebookPayloadLimit {
		return status.Error(codes.ResourceExhausted, "BATCH_TOO_LARGE: notebook payload exceeds 3 MiB")
	}
	if bytes.Equal(bytes.TrimSpace(raw), []byte("null")) {
		return notebookInvalid("JSON object required")
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		return notebookInvalid("invalid JSON: " + err.Error())
	}
	if dec.Decode(new(any)) != io.EOF {
		return notebookInvalid("one JSON object required")
	}
	return nil
}

func (q *notebookQuery) validate(requireID bool) error {
	if requireID {
		if _, err := notebookUUID(q.ID); err != nil {
			return err
		}
	}
	if q.Limit < 0 || q.Limit > 200 || len(q.Cursor) > 100 || utf8.RuneCountInString(q.Q) > 100 || q.SubjectID < 0 {
		return notebookInvalid("invalid pagination/filter")
	}
	if q.Cursor != "" {
		if _, err := notebookUUID(q.Cursor); err != nil {
			return notebookInvalid("invalid cursor")
		}
	}
	if q.Limit == 0 {
		q.Limit = 50
	}
	return nil
}

func notebookUUID(raw string) (uuid.UUID, error) {
	id, err := uuid.Parse(raw)
	if err != nil || id == uuid.Nil {
		return uuid.Nil, notebookInvalid("nonzero UUID required")
	}
	return id, nil
}

func notebookDBError(err error) error {
	if err == nil {
		return nil
	}
	if _, ok := status.FromError(err); ok {
		return err
	}
	if errors.Is(err, pgx.ErrNoRows) {
		return status.Error(codes.NotFound, "notebook entity not found")
	}
	var pgerr *pgconn.PgError
	if errors.As(err, &pgerr) {
		switch pgerr.Code {
		case "23505":
			return status.Error(codes.AlreadyExists, "UUID or relationship conflict")
		case "23503", "23514", "22P02":
			return notebookInvalid("invalid notebook reference or value")
		case "40001", "40P01":
			return status.Error(codes.Aborted, "concurrent change; retry")
		}
	}
	return status.Error(codes.Internal, "notebook operation failed")
}

func notebookJSON(ctx context.Context, tx pgx.Tx, sql string, args ...any) (json.RawMessage, error) {
	var raw []byte
	err := tx.QueryRow(ctx, sql, args...).Scan(&raw)
	return json.RawMessage(raw), err
}

func notebookValue(v any) json.RawMessage {
	raw, _ := json.Marshal(v)
	return raw
}

// Every operation authenticates an active user; no generic SQL/table operation is exposed.
func (s *MistakeServer) Notebook(ctx context.Context, req *mistakev1.NotebookRequest) (*mistakev1.NotebookResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if req == nil || len(req.Operation) > 80 {
		return nil, notebookInvalid("missing request or invalid operation")
	}
	if len(req.Payload) > notebookPayloadLimit {
		return nil, status.Error(codes.ResourceExhausted, "BATCH_TOO_LARGE: notebook payload exceeds 3 MiB")
	}
	if _, delegated, actorErr := coordinationActor(ctx, uid); actorErr != nil {
		return nil, actorErr
	} else if delegated && req.Operation != "learning.plan-proposal.create" && req.Operation != "learning.companion.create" && req.Operation != "study.plan.create" {
		if strings.HasPrefix(req.Operation, "learning.analytics.") || strings.HasPrefix(req.Operation, "learning.report.") || strings.HasPrefix(req.Operation, "learning.session.") || strings.HasPrefix(req.Operation, "learning.tutor.") || strings.HasPrefix(req.Operation, "learning.assessment.") {
			return nil, status.Error(codes.PermissionDenied, "optional learning analytics are owner-only")
		}
		readOnly := strings.HasSuffix(req.Operation, ".get") || strings.HasSuffix(req.Operation, ".list") ||
			req.Operation == "study.report" || req.Operation == "study.hints" || req.Operation == "evidence.summary" ||
			req.Operation == "evidence.remediation" || req.Operation == "notebook.items"
		if !readOnly {
			return nil, status.Error(codes.PermissionDenied, "delegated callers cannot perform learner actions")
		}
	}
	var active bool
	if err = s.pool.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM users WHERE id=$1 AND deleted_at IS NULL)`, uid).Scan(&active); err != nil {
		return nil, notebookDBError(err)
	}
	if !active {
		return nil, status.Error(codes.Unauthenticated, "active user required")
	}
	if strings.HasPrefix(req.Operation, "study.") {
		raw, err := s.studyOperation(ctx, uid, req.Operation, json.RawMessage(req.Payload))
		if err != nil {
			return nil, err
		}
		return &mistakev1.NotebookResponse{Payload: raw}, nil
	}
	tx, err := s.pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.RepeatableRead})
	if err != nil {
		return nil, notebookDBError(err)
	}
	defer tx.Rollback(ctx)
	// Serialize this domain's multi-row writes per tenant, including restore and merge.
	if _, err = tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1,34))`, uid.String()); err != nil {
		return nil, notebookDBError(err)
	}
	if err = tx.QueryRow(ctx, `SELECT true FROM users WHERE id=$1 AND deleted_at IS NULL FOR SHARE`, uid).Scan(&active); err != nil {
		return nil, status.Error(codes.Unauthenticated, "active user required")
	}
	var raw json.RawMessage
	switch req.Operation {
	case "learning.tutor.create", "learning.tutor.list", "learning.tutor.get", "learning.tutor.delete", "learning.tutor.delete-all",
		"learning.tutor.preview", "learning.tutor.send", "learning.tutor.feedback",
		"learning.tutor.models", "learning.tutor.select-model",
		"learning.assessment.create", "learning.assessment.list", "learning.assessment.get", "learning.assessment.delete", "learning.assessment.delete-all",
		"learning.assessment.preview", "learning.assessment.transcription", "learning.assessment.rubric", "learning.assessment.grade",
		"learning.assessment.feedback", "learning.assessment.finalize",
		"learning.mnemonic.preview", "learning.mnemonic.generate":
		raw, err = s.learningAIOperation(ctx, tx, uid, req.Operation, req.Payload, s.learningLLM)
	case "learning.session.current", "learning.session.start", "learning.session.get",
		"learning.session.heartbeat", "learning.session.command", "learning.session.delete":
		raw, err = learningSessionOperation(ctx, tx, uid, req.Operation, req.Payload, time.Now().UTC())
	case "learning.analytics.preferences.get", "learning.analytics.preferences.update",
		"learning.analytics.get", "learning.analytics.delete", "learning.analytics.feedback", "learning.analytics.feedback.list",
		"learning.analytics.events.record", "learning.analytics.events.list",
		"learning.report.subscription.get", "learning.report.subscription.update",
		"learning.report.list", "learning.report.get",
		"learning.mnemonic.recall", "learning.mnemonic.recall.summary":
		raw, err = learningAnalyticsOperation(ctx, tx, uid, req.Operation, req.Payload, time.Now().UTC())
	case "learning.daily.get", "learning.progress.get", "learning.diagnosis.get",
		"learning.plan-proposal.create", "learning.plan-proposal.list", "learning.plan-proposal.respond",
		"learning.companion.create", "learning.teacher-share.create", "learning.teacher-share.list", "learning.teacher-share.revoke",
		"learning.teacher-review.list", "learning.teacher-review.get", "learning.teacher-review.submit", "learning.teacher-review.dispute", "learning.feedback.list":
		raw, err = s.learningCoordination(ctx, tx, uid, req.Operation, req.Payload)
	case "paper.list", "paper.get", "paper.create", "paper.update", "paper.delete",
		"work.list", "work.get", "work.create", "work.feedback", "work.review":
		raw, err = s.priorityRecords(ctx, tx, uid, req.Operation, req.Payload)
	case "evidence.check.create", "evidence.check.list", "evidence.check.get", "evidence.check.submit", "evidence.check.reveal",
		"evidence.material.create", "evidence.material.list", "evidence.material.get", "evidence.material.update", "evidence.material.complete",
		"evidence.remediation", "evidence.summary":
		raw, err = s.learningEvidence(ctx, tx, uid, req.Operation, req.Payload)
	case "learning.get", "learning.put", "attempt.list", "attempt.create":
		raw, err = s.notebookLearning(ctx, tx, uid, req.Operation, req.Payload)
	case "notebook.list", "notebook.get", "notebook.create", "notebook.update", "notebook.delete",
		"notebook.items", "notebook.add", "notebook.remove":
		raw, err = s.notebookCollection(ctx, tx, uid, req.Operation, req.Payload)
	case "duplicates.find", "duplicates.merge", "recycle.list", "recycle.restore":
		raw, err = s.notebookLifecycle(ctx, tx, uid, req.Operation, req.Payload)
	case "backup.export", "backup.restore":
		raw, err = s.notebookBackup(ctx, tx, uid, req.Operation, req.Payload)
	default:
		err = notebookInvalid("unsupported notebook operation")
	}
	if err != nil {
		return nil, notebookDBError(err)
	}
	if len(raw) > notebookPayloadLimit {
		return nil, status.Error(codes.ResourceExhausted, "BATCH_TOO_LARGE: notebook result exceeds 3 MiB")
	}
	if err = tx.Commit(ctx); err != nil {
		return nil, notebookDBError(err)
	}
	return &mistakev1.NotebookResponse{Payload: raw}, nil
}

func notebookOwnMistake(ctx context.Context, tx pgx.Tx, uid uuid.UUID, id string, includeDeleted bool) error {
	if _, err := notebookUUID(id); err != nil {
		return err
	}
	var found string
	return tx.QueryRow(ctx, `SELECT id::text FROM mistakes WHERE id=$1 AND user_id=$2
		AND ($3 OR deleted_at IS NULL) FOR UPDATE`, id, uid, includeDeleted).Scan(&found)
}

func notebookPage(items []json.RawMessage, limit int) json.RawMessage {
	result := struct {
		Items []json.RawMessage `json:"items"`
		Next  string            `json:"next_cursor,omitempty"`
	}{Items: items}
	if result.Items == nil {
		result.Items = []json.RawMessage{}
	}
	if len(items) > limit {
		result.Items = items[:limit]
		var last struct {
			ID string `json:"id"`
		}
		_ = json.Unmarshal(result.Items[limit-1], &last)
		result.Next = last.ID
	}
	return notebookValue(result)
}

func notebookRows(ctx context.Context, tx pgx.Tx, sql string, args ...any) ([]json.RawMessage, error) {
	rows, err := tx.Query(ctx, sql, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	items := []json.RawMessage{}
	totalBytes := 0
	for rows.Next() {
		var raw []byte
		if err := rows.Scan(&raw); err != nil {
			return nil, err
		}
		totalBytes += len(raw)
		if totalBytes > notebookPayloadLimit {
			return nil, status.Error(codes.ResourceExhausted, "BATCH_TOO_LARGE: notebook result exceeds 3 MiB")
		}
		items = append(items, json.RawMessage(raw))
	}
	return items, rows.Err()
}
