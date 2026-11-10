package server_test

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

func TestReviewAttemptGradesPendingAndDeadLetterSmoke(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	for _, tc := range []struct {
		name      string
		gradedBy  any
		setStatus string
	}{
		{name: "pending", gradedBy: nil, setStatus: "IN_PROGRESS"},
		{name: "dead letter", gradedBy: "REVIEW", setStatus: "FINISHED"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			student, reviewer := uuid.New(), uuid.New()
			itemID, problemID := setupPracticeGraph(t, ctx, pool, student)
			var setID uuid.UUID
			if err := pool.QueryRow(ctx, `SELECT set_id FROM practice_items WHERE id=$1`, itemID).Scan(&setID); err != nil {
				t.Fatal(err)
			}
			if _, err := pool.Exec(ctx, `UPDATE practice_sets SET status=$2,score=NULL,finished_at=NULL WHERE id=$1`, setID, tc.setStatus); err != nil {
				t.Fatal(err)
			}
			attemptID := uuid.New()
			if _, err := pool.Exec(ctx, `INSERT INTO practice_attempts(id,item_id,problem_id,user_id,user_answer,is_correct,graded_by,provisional)
				VALUES($1,$2,$3,$4,'student answer',NULL,$5,true)`, attemptID, itemID, problemID, student, tc.gradedBy); err != nil {
				t.Fatal(err)
			}
			srv := server.NewPracticeServer(pool, nil)
			reviewerCtx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: reviewer, Type: auth.TokenInternal, Service: "org-svc"})
			review, err := srv.ReviewAttempt(reviewerCtx, &practicev1.ReviewAttemptRequest{
				StudentId: student.String(), SetId: setID.String(), AttemptId: attemptID.String(),
				ScoreRatio: 0.5, Comment: "half credit",
			})
			if err != nil || review.Review == nil || review.Review.Version != 1 {
				t.Fatalf("create review: %+v %v", review, err)
			}
			assertAttemptReview(t, pool, setID, attemptID, false, 50, 0.5)

			review, err = srv.ReviewAttempt(reviewerCtx, &practicev1.ReviewAttemptRequest{
				StudentId: student.String(), SetId: setID.String(), AttemptId: attemptID.String(),
				ScoreRatio: 1, Comment: "full credit", ExpectedVersion: 1,
			})
			if err != nil || review.Review == nil || review.Review.Version != 2 {
				t.Fatalf("update review: %+v %v", review, err)
			}
			assertAttemptReview(t, pool, setID, attemptID, true, 100, 1)
			if _, err := srv.ReviewAttempt(reviewerCtx, &practicev1.ReviewAttemptRequest{
				StudentId: student.String(), SetId: setID.String(), AttemptId: attemptID.String(),
				ScoreRatio: 0, ExpectedVersion: 1,
			}); status.Code(err) != codes.Aborted {
				t.Fatalf("stale review version must conflict: %v", err)
			}

			studentCtx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: student})
			result, err := srv.GetResult(studentCtx, &practicev1.GetResultRequest{Id: setID.String()})
			if err != nil {
				t.Fatal(err)
			}
			if result.Earned == nil || *result.Earned != 1 || result.Total == nil || *result.Total != 1 || len(result.Items) != 1 {
				t.Fatalf("review was not reflected in result: %+v", result)
			}
			item := result.Items[0]
			if item.Review == nil || item.Review.Version != 2 || item.ScoreRatio == nil || *item.ScoreRatio != 1 || item.IsCorrect == nil || !*item.IsCorrect || item.Provisional {
				t.Fatalf("wrong reviewed result item: %+v", item)
			}
		})
	}
}

func assertAttemptReview(t *testing.T, pool *pgxpool.Pool, setID, attemptID uuid.UUID, wantCorrect bool, wantScore, wantRatio float64) {
	t.Helper()
	var correct bool
	var gradedBy, status string
	var ratio, score float64
	var provisional bool
	if err := pool.QueryRow(context.Background(), `SELECT a.is_correct,a.graded_by,a.score_ratio,a.provisional,s.status::text,s.score
		FROM practice_attempts a JOIN practice_items i ON i.id=a.item_id JOIN practice_sets s ON s.id=i.set_id
		WHERE a.id=$1 AND s.id=$2`, attemptID, setID).Scan(&correct, &gradedBy, &ratio, &provisional, &status, &score); err != nil {
		t.Fatal(err)
	}
	if correct != wantCorrect || gradedBy != "MANUAL" || ratio != wantRatio || provisional || status != "FINISHED" || score != wantScore {
		t.Fatalf("correct=%v graded_by=%s ratio=%v provisional=%v status=%s score=%v", correct, gradedBy, ratio, provisional, status, score)
	}
}
