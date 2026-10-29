package server_test

// 冒烟测试：ops 面处置闭环（SMOKE_DATABASE_URL 启用，默认跳过）。

import (
	"context"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

func TestOpsResolveAndRequeueSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()

	uid, mid, taskID, pid := uuid.New(), uuid.New(), uuid.New(), uuid.New()
	setID, itemID, aid := uuid.New(), uuid.New(), uuid.New()
	mustExec := func(sql string, args ...any) {
		t.Helper()
		if _, err := pool.Exec(ctx, sql, args...); err != nil {
			t.Fatalf("%s: %v", sql, err)
		}
	}
	mustExec(`INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "8"+uid.String()[:10])
	mustExec(`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`)
	mustExec(`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`, mid, uid)
	mustExec(`INSERT INTO generation_tasks (id, user_id, mistake_id, gen_type) VALUES ($1, $2, $3, 'VARIANT')`, taskID, uid, mid)
	mustExec(`INSERT INTO generated_problems (id, task_id, user_id, mistake_id, content, status)
	          VALUES ($1, $2, $3, $4, '{"stem_text":"p"}', 'FLAGGED')`, pid, taskID, uid, mid)
	mustExec(`INSERT INTO practice_sets (id, user_id, source, status, total_count) VALUES ($1, $2, 'MANUAL', 'FINISHED', 1)`, setID, uid)
	mustExec(`INSERT INTO practice_items (id, set_id, problem_id, mistake_id, seq) VALUES ($1, $2, $3, $4, 1)`, itemID, setID, pid, mid)
	mustExec(`INSERT INTO practice_attempts (id, item_id, user_id, problem_id, user_answer, graded_by, grade_retry_count, grade_last_error)
	          VALUES ($1, $2, $3, $4, 'x', 'REVIEW', 3, 'boom')`, aid, itemID, uid, pid)

	ops := server.NewOpsServer(pool)

	list, err := ops.ListFlaggedProblems(ctx, &practicev1.ListFlaggedProblemsRequest{Limit: 200})
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, p := range list.Problems {
		found = found || p.ProblemId == pid.String()
	}
	if !found {
		t.Fatal("flagged problem not listed")
	}
	for i := 0; i < 2; i++ { // 重复处置幂等
		if _, err := ops.ResolveFlaggedProblem(ctx, &practicev1.ResolveFlaggedProblemRequest{ProblemId: pid.String(), Resolution: practicev1.FlagResolution_DISABLE}); err != nil {
			t.Fatalf("disable #%d: %v", i, err)
		}
	}
	var st string
	if err := pool.QueryRow(ctx, `SELECT status FROM generated_problems WHERE id=$1`, pid).Scan(&st); err != nil || st != "REMOVED" {
		t.Fatalf("status = %q err=%v", st, err)
	}
	if _, err := ops.ResolveFlaggedProblem(ctx, &practicev1.ResolveFlaggedProblemRequest{ProblemId: pid.String(), Resolution: practicev1.FlagResolution_DISMISS}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("dismiss of removed problem = %v, want FailedPrecondition", err)
	}

	dl, err := ops.ListGradingDeadLetters(ctx, &practicev1.ListGradingDeadLettersRequest{Limit: 200})
	if err != nil {
		t.Fatal(err)
	}
	found = false
	for _, d := range dl.DeadLetters {
		found = found || d.AttemptId == aid.String()
	}
	if !found {
		t.Fatal("dead letter not listed")
	}
	for i := 0; i < 2; i++ {
		if _, err := ops.RequeueGrading(ctx, &practicev1.RequeueGradingRequest{AttemptId: aid.String()}); err != nil {
			t.Fatalf("requeue #%d: %v", i, err)
		}
	}
	var gradedBy *string
	var retries int
	if err := pool.QueryRow(ctx, `SELECT graded_by, grade_retry_count FROM practice_attempts WHERE id=$1`, aid).Scan(&gradedBy, &retries); err != nil {
		t.Fatal(err)
	}
	if gradedBy != nil || retries != 0 {
		t.Fatalf("requeue state graded_by=%v retries=%d", gradedBy, retries)
	}
}
