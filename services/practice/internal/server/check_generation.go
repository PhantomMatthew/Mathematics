package server

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type checkGenerationRequest struct {
	Source     int32    `json:"source"`
	MistakeIDs []string `json:"mistake_ids"`
	KpID       int64    `json:"kp_id"`
	PerMistake int32    `json:"per_mistake"`
	TimeLimitS *int32   `json:"time_limit_s"`
}

func checkGenerationInput(req *practicev1.CreatePracticeSetRequest) checkGenerationRequest {
	input := checkGenerationRequest{Source: int32(req.Source), MistakeIDs: make([]string, len(req.MistakeIds)),
		KpID: req.KpId, PerMistake: req.PerMistake, TimeLimitS: req.TimeLimitS}
	for i, raw := range req.MistakeIds {
		if id, err := uuid.Parse(raw); err == nil {
			input.MistakeIDs[i] = id.String()
		} else {
			input.MistakeIDs[i] = raw
		}
	}
	return input
}

func (s *PracticeServer) createCheckPracticeSet(ctx context.Context, uid uuid.UUID, req *practicev1.CreatePracticeSetRequest) (*practicev1.CreatePracticeSetResponse, error) {
	requestID, err := uuid.Parse(req.GetCheckRequestId())
	if err != nil || requestID == uuid.Nil {
		return nil, status.Error(codes.InvalidArgument, "check_request_id must be a nonzero UUID")
	}
	input := checkGenerationInput(req)
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin check generation: %v", err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1,38))`, uid.String()+":"+requestID.String()); err != nil {
		return nil, status.Errorf(codes.Internal, "lock check generation: %v", err)
	}
	var active bool
	if err := tx.QueryRow(ctx, `SELECT true FROM users WHERE id=$1 AND deleted_at IS NULL FOR SHARE`, uid).Scan(&active); errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.Unauthenticated, "active user required")
	} else if err != nil {
		return nil, status.Errorf(codes.Internal, "check active user: %v", err)
	}
	var setID uuid.UUID
	var setStatus string
	var savedPayload []byte
	err = tx.QueryRow(ctx, `SELECT id,status::text,check_request_payload FROM practice_sets
		WHERE user_id=$1 AND check_request_id=$2 FOR UPDATE`, uid, requestID).Scan(&setID, &setStatus, &savedPayload)
	if err == nil {
		var saved checkGenerationRequest
		if json.Unmarshal(savedPayload, &saved) != nil || !reflect.DeepEqual(input, saved) {
			return nil, status.Error(codes.AlreadyExists, "check_request_id already used with a different generation request")
		}
		if err := tx.Commit(ctx); err != nil {
			return nil, status.Errorf(codes.Internal, "commit check retry: %v", err)
		}
		return &practicev1.CreatePracticeSetResponse{SetId: setID.String(),
			Status: practicev1.PracticeSetStatus(practicev1.PracticeSetStatus_value[setStatus])}, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Errorf(codes.Internal, "lookup check generation: %v", err)
	}
	if req.Source != practicev1.PracticeSource_MANUAL || len(req.MistakeIds) != 1 || req.PerMistake != 1 || req.KpId != 0 {
		return nil, status.Error(codes.InvalidArgument, "check generation requires MANUAL, exactly one mistake_id, per_mistake=1 and no kp_id")
	}
	mistakeID, err := uuid.Parse(req.MistakeIds[0])
	if err != nil || mistakeID == uuid.Nil {
		return nil, status.Error(codes.InvalidArgument, "invalid source mistake_id")
	}
	if req.TimeLimitS != nil && (*req.TimeLimitS < 0 || *req.TimeLimitS > 86400) {
		return nil, status.Error(codes.InvalidArgument, "time_limit_s must be between 0 and 86400")
	}
	var subject int16
	if err := tx.QueryRow(ctx, `SELECT subject_id FROM mistakes
		WHERE id=$1 AND user_id=$2 AND deleted_at IS NULL FOR SHARE`, mistakeID, uid).Scan(&subject); errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "owned active source mistake not found")
	} else if err != nil {
		return nil, status.Errorf(codes.Internal, "check source mistake: %v", err)
	}
	// Different check keys share the owner's quota lock; exact retries never consume quota.
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1,38))`, uid.String()); err != nil {
		return nil, status.Errorf(codes.Internal, "lock check quota: %v", err)
	}
	q := sqlcdb.New(tx)
	today, err := q.CountSetsCreatedToday(ctx, uid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "count today check sets: %v", err)
	}
	if today >= int64(s.dailyGenerateLimit) {
		return nil, status.Errorf(codes.ResourceExhausted, "QUOTA_EXCEEDED: daily generation limit reached (%d)", s.dailyGenerateLimit)
	}
	set, err := q.InsertPracticeSet(ctx, sqlcdb.InsertPracticeSetParams{
		UserID: uid, Source: "MANUAL", TotalCount: 1, SubjectID: pgtype.Int2{Int16: subject, Valid: true},
		TimeLimitS: pgtype.Int4{Int32: req.GetTimeLimitS(), Valid: req.TimeLimitS != nil},
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "insert check practice set: %v", err)
	}
	raw, err := json.Marshal(input)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "encode check request: %v", err)
	}
	if _, err := tx.Exec(ctx, `UPDATE practice_sets SET check_request_id=$3,check_request_payload=$4
		WHERE id=$1 AND user_id=$2`, set.ID, uid, requestID, raw); err != nil {
		return nil, status.Errorf(codes.Internal, "save check request key: %v", err)
	}
	if _, err := q.InsertGenerationTask(ctx, sqlcdb.InsertGenerationTaskParams{
		UserID: uid, MistakeID: mistakeID, GenType: "VARIANT", Count: 1,
		TemplateID:  pgtype.Text{String: defaultTemplateID, Valid: true},
		TemplateVer: pgtype.Int4{Int32: 1, Valid: true}, PracticeSetID: pgtype.UUID{Bytes: set.ID, Valid: true},
	}); err != nil {
		return nil, status.Errorf(codes.Internal, "insert check generation task: %v", err)
	}
	event, err := eventbus.NewEvent(eventbus.TopicGenerationRequested, generationRequestedPayload{UserID: uid, SetID: set.ID})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "build check generation event: %v", err)
	}
	if err := (outbox.Publisher{}).PublishTx(ctx, tx, eventbus.TopicGenerationRequested, uid.String(), event); err != nil {
		return nil, status.Errorf(codes.Internal, "publish check generation event: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit check generation: %v", err)
	}
	return &practicev1.CreatePracticeSetResponse{SetId: set.ID.String(), Status: practicev1.PracticeSetStatus_GENERATING}, nil
}
