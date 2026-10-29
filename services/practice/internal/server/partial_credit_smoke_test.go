package server_test

// 冒烟测试：GetResult 的部分分视图（score_ratio / rubric / earned / total）与旧记录兼容。

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

func TestGetResultPartialCreditSmoke(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	mustExec := func(sql string, args ...any) {
		t.Helper()
		if _, err := pool.Exec(ctx, sql, args...); err != nil {
			t.Fatalf("%s: %v", sql, err)
		}
	}
	uid, mid, taskID, setID := uuid.New(), uuid.New(), uuid.New(), uuid.New()
	mustExec(`INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "9"+uid.String()[:10])
	mustExec(`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`)
	mustExec(`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`, mid, uid)
	mustExec(`INSERT INTO generation_tasks (id, user_id, mistake_id, gen_type) VALUES ($1, $2, $3, 'VARIANT')`, taskID, uid, mid)
	mustExec(`INSERT INTO practice_sets (id, user_id, source, status, total_count, score) VALUES ($1, $2, 'MANUAL', 'FINISHED', 3, 50)`, setID, uid)
	// 0: 部分分 0.5；1: 旧记录全对（无 score_ratio）；2: 待判分
	for i, a := range []struct {
		correct *bool
		ratio   *float64
		rubric  string
	}{
		{ptrBool(false), ptrF(0.5), `[{"point":"论点","awarded":true,"reason":"明确"},{"point":"论据","awarded":false}]`},
		{ptrBool(true), nil, ""},
		{nil, nil, ""},
	} {
		pid, itemID := uuid.New(), uuid.New()
		mustExec(`INSERT INTO generated_problems (id, task_id, user_id, mistake_id, content) VALUES ($1, $2, $3, $4, '{"stem_text":"p","answer":"a"}')`, pid, taskID, uid, mid)
		mustExec(`INSERT INTO practice_items (id, set_id, problem_id, mistake_id, seq) VALUES ($1, $2, $3, $4, $5)`, itemID, setID, pid, mid, i+1)
		var rubric any
		if a.rubric != "" {
			rubric = a.rubric
		}
		mustExec(`INSERT INTO practice_attempts (id, item_id, user_id, problem_id, user_answer, is_correct, score_ratio, rubric, graded_by)
		          VALUES ($1, $2, $3, $4, 'x', $5, $6, $7::jsonb, CASE WHEN $5::boolean IS NULL THEN NULL ELSE 'LLM' END)`,
			uuid.New(), itemID, uid, pid, a.correct, a.ratio, rubric)
	}

	srv := server.NewPracticeServer(pool, nil)
	res, err := srv.GetResult(auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid}), &practicev1.GetResultRequest{Id: setID.String()})
	if err != nil {
		t.Fatal(err)
	}
	if res.Earned == nil || res.Total == nil || *res.Earned != 1.5 || *res.Total != 2 {
		t.Fatalf("earned/total = %v/%v, want 1.5/2", res.Earned, res.Total)
	}
	it := res.Items
	if it[0].ScoreRatio == nil || *it[0].ScoreRatio != 0.5 || *it[0].IsCorrect || len(it[0].Rubric) != 2 || !it[0].Rubric[0].Awarded {
		t.Fatalf("partial item: %+v", it[0])
	}
	if it[1].ScoreRatio == nil || *it[1].ScoreRatio != 1 || len(it[1].Rubric) != 0 {
		t.Fatalf("legacy correct item must expose ratio 1: %+v", it[1])
	}
	if it[2].ScoreRatio != nil || it[2].IsCorrect != nil {
		t.Fatalf("pending item must have no ratio: %+v", it[2])
	}
}

func ptrBool(b bool) *bool    { return &b }
func ptrF(f float64) *float64 { return &f }
