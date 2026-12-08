package server_test

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

func TestSubmissionRetryPreservesPendingGrading(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	uid := uuid.New()
	setID, objective, subjective, _ := setupMixedSet(t, ctx, pool, uid)
	srv := server.NewPracticeServer(pool, nil, server.WithSubjectProvider(smokeSubjectProfiles{}))
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	req := &practicev1.SubmitAnswersRequest{SetId: setID.String(), Answers: []*practicev1.Answer{
		{ItemId: objective.String(), AttemptId: uuid.NewString(), UserAnswer: "42"},
		{ItemId: subjective.String(), AttemptId: uuid.NewString(), UserAnswer: "My reasoning"},
	}}
	for range 2 {
		resp, err := srv.SubmitAnswers(sctx, req)
		if err != nil {
			t.Fatal(err)
		}
		if resp.PendingLlm != 1 {
			t.Fatalf("pending_llm = %d, want 1", resp.PendingLlm)
		}
		result, err := srv.GetResult(sctx, &practicev1.GetResultRequest{Id: setID.String()})
		if err != nil {
			t.Fatal(err)
		}
		if result.Set.Status == practicev1.PracticeSetStatus_FINISHED {
			t.Fatal("retry finalized a set with an ungraded answer")
		}
		for _, item := range result.Items {
			if item.Problem.GetAnswer() != "" || item.Problem.GetAnalysis() != "" {
				t.Fatal("retry revealed answers before grading completed")
			}
		}
	}
	var attempts, events int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM practice_attempts WHERE user_id=$1`, uid).Scan(&attempts); err != nil {
		t.Fatal(err)
	}
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM outbox_events WHERE event_type='grading.requested' AND payload->>'user_id'=$1`, uid.String()).Scan(&events); err != nil {
		t.Fatal(err)
	}
	if attempts != 2 || events != 1 {
		t.Fatalf("retry duplicated work: attempts=%d events=%d", attempts, events)
	}
}

func TestFailedSetStatusSurvivesReadAndSync(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	uid := uuid.New()
	itemID, _ := setupPracticeGraph(t, ctx, pool, uid)
	var setID uuid.UUID
	if err := pool.QueryRow(ctx, `UPDATE practice_sets SET status='FAILED'
		WHERE id=(SELECT set_id FROM practice_items WHERE id=$1) RETURNING id`, itemID).Scan(&setID); err != nil {
		t.Fatal(err)
	}
	srv := server.NewPracticeServer(pool, nil)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	detail, err := srv.GetPracticeSet(sctx, &practicev1.GetPracticeSetRequest{Id: setID.String()})
	if err != nil {
		t.Fatal(err)
	}
	if detail.Set.Status.String() != "FAILED" {
		t.Fatalf("failed status lost: %s", detail.Set.Status)
	}
	pull, err := srv.SyncPull(sctx, &practicev1.SyncPullRequest{})
	if err != nil {
		t.Fatal(err)
	}
	for _, change := range pull.Changes {
		if change.EntityType != "practice_set" || change.EntityId != setID.String() {
			continue
		}
		var payload struct{ Status string }
		if err := json.Unmarshal(change.Payload, &payload); err != nil {
			t.Fatal(err)
		}
		if payload.Status != "FAILED" {
			t.Fatalf("failed sync status lost: %s", change.Payload)
		}
		return
	}
	t.Fatal("failed set missing from sync")
}
