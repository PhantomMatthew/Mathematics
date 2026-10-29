package worker

// 冒烟测试：套卷超时兜底（SMOKE_DATABASE_URL 启用，默认跳过）。
// GENERATING 超时且无未完成任务：有有效题 → READY；无题 → FAILED 终态。

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestSweepStuckSetsSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "5"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"原题"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	old := time.Now().Add(-time.Hour) // 远超 15 分钟超时线
	mkSet := func() (setID, taskID uuid.UUID) {
		if err := pool.QueryRow(ctx,
			`INSERT INTO practice_sets (user_id, source, status, total_count, created_at)
			 VALUES ($1, 'MANUAL', 'GENERATING', 1, $2) RETURNING id`, uid, old).Scan(&setID); err != nil {
			t.Fatalf("insert set: %v", err)
		}
		if err := pool.QueryRow(ctx,
			`INSERT INTO generation_tasks (user_id, mistake_id, gen_type, count, practice_set_id, status)
			 VALUES ($1, $2, 'VARIANT', 1, $3, 'FAILED') RETURNING id`,
			uid, mistakeID, setID).Scan(&taskID); err != nil {
			t.Fatalf("insert task: %v", err)
		}
		return setID, taskID
	}

	// 套卷 A：任务全 FAILED 但有有效生成题 → 应组装 READY
	setA, taskA := mkSet()
	// embedding 留 NULL（读路径均为显式列清单，不扫向量列）
	if _, err := pool.Exec(ctx,
		`INSERT INTO generated_problems (task_id, user_id, mistake_id, content, confidence_score, verify_method)
		 VALUES ($1, $2, $3, '{"stem_text":"变式","answer":"42"}', 0.9, 'CROSS_MODEL')`,
		taskA, uid, mistakeID); err != nil {
		t.Fatalf("insert problem: %v", err)
	}
	// 套卷 B：任务全 FAILED 且无有效题 → 应 FAILED 终态
	setB, _ := mkSet()
	// 套卷 C：新建未超时 → 不动
	var setC uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_sets (user_id, source, status, total_count) VALUES ($1, 'MANUAL', 'GENERATING', 1) RETURNING id`,
		uid).Scan(&setC); err != nil {
		t.Fatalf("insert set C: %v", err)
	}

	w := New(pool, nil)
	w.sweepStuckSets(ctx)

	statusOf := func(id uuid.UUID) string {
		var s string
		if err := pool.QueryRow(ctx, `SELECT status FROM practice_sets WHERE id = $1`, id).Scan(&s); err != nil {
			t.Fatal(err)
		}
		return s
	}
	if s := statusOf(setA); s != "READY" {
		t.Fatalf("套卷 A 应 READY, got %s", s)
	}
	if s := statusOf(setB); s != "FAILED" {
		t.Fatalf("套卷 B 应 FAILED, got %s", s)
	}
	if s := statusOf(setC); s != "GENERATING" {
		t.Fatalf("套卷 C 未超时不动, got %s", s)
	}

	// A 的题目已组装入卷
	var itemCount int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM practice_items WHERE set_id = $1`, setA).Scan(&itemCount); err != nil {
		t.Fatal(err)
	}
	if itemCount != 1 {
		t.Fatalf("套卷 A 应组装 1 题, got %d", itemCount)
	}
	_ = pgtype.UUID{}
}

func TestGraderManualBackfillSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	// 链路：user → mistake → set(FINISHED) → task → problem → item → 死信后人工裁定的作答
	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "4"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"原题"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	var setID, taskID, problemID, itemID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_sets (user_id, source, status, total_count) VALUES ($1, 'MANUAL', 'FINISHED', 1) RETURNING id`,
		uid).Scan(&setID); err != nil {
		t.Fatalf("insert set: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO generation_tasks (user_id, mistake_id, gen_type, count, practice_set_id) VALUES ($1, $2, 'VARIANT', 1, $3) RETURNING id`,
		uid, mistakeID, setID).Scan(&taskID); err != nil {
		t.Fatalf("insert task: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO generated_problems (task_id, user_id, mistake_id, content, confidence_score, verify_method)
		 VALUES ($1, $2, $3, '{"stem_text":"证明题","answer":"长答案长答案长答案长答案长答案长答案长答案"}', 0.9, 'CROSS_MODEL') RETURNING id`,
		taskID, uid, mistakeID).Scan(&problemID); err != nil {
		t.Fatalf("insert problem: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_items (set_id, problem_id, mistake_id, seq) VALUES ($1, $2, $3, 1) RETURNING id`,
		setID, problemID, mistakeID).Scan(&itemID); err != nil {
		t.Fatalf("insert item: %v", err)
	}
	attemptID := uuid.New()
	// runbook 人工裁定后的状态：REVIEW 死信 → MANUAL 判对（is_correct 有值，未回灌）
	if _, err := pool.Exec(ctx,
		`INSERT INTO practice_attempts (id, item_id, problem_id, user_id, user_answer, is_correct, graded_by)
		 VALUES ($1, $2, $3, $4, '学生作答', true, 'MANUAL')`,
		attemptID, itemID, problemID, uid); err != nil {
		t.Fatalf("insert attempt: %v", err)
	}
	t.Cleanup(func() {
		_, _ = pool.Exec(context.Background(), `DELETE FROM practice_attempts WHERE id = $1`, attemptID)
	})

	g := NewGrader(pool, &fakeGraderLLM{})
	g.backfillManual(ctx)

	// 已标记回灌 + practice.graded 事件落 outbox（载荷同判分路径）
	var backfilled bool
	if err := pool.QueryRow(ctx,
		`SELECT mastery_backfill_at IS NOT NULL FROM practice_attempts WHERE id = $1`, attemptID,
	).Scan(&backfilled); err != nil {
		t.Fatal(err)
	}
	if !backfilled {
		t.Fatal("mastery_backfill_at 未置位")
	}
	var payload []byte
	if err := pool.QueryRow(ctx,
		`SELECT payload FROM outbox_events WHERE event_type = 'practice.graded' AND payload->>'attempt_id' = $1`,
		attemptID.String()).Scan(&payload); err != nil {
		t.Fatalf("补回灌事件缺失: %v", err)
	}

	// 幂等：再次 backfill 不重复发事件
	g.backfillManual(ctx)
	var eventCount int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_type = 'practice.graded' AND payload->>'attempt_id' = $1`,
		attemptID.String()).Scan(&eventCount); err != nil {
		t.Fatal(err)
	}
	if eventCount != 1 {
		t.Fatalf("补回灌应只发一次, got %d", eventCount)
	}
}
