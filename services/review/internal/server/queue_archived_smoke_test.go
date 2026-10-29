package server_test

// 冒烟测试：归档错题不进复习队列 / 不被 catch-up 改期，且取消归档后按原计划恢复
// （SMOKE_DATABASE_URL 启用，默认跳过）。

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/review/internal/server"
)

func TestArchivedMistakeLeavesQueueSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "6"+uid.String()[:10]); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	liveID, archID := uuid.New(), uuid.New()
	due := time.Now().Add(-30 * 24 * time.Hour).UTC().Truncate(time.Microsecond)
	planOf := map[uuid.UUID]uuid.UUID{}
	for _, id := range []uuid.UUID{liveID, archID} {
		if _, err := pool.Exec(ctx, `INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`, id, uid); err != nil {
			t.Fatal(err)
		}
		pid := uuid.New()
		planOf[id] = pid
		if _, err := pool.Exec(ctx, `INSERT INTO review_plans (id, user_id, mistake_id, next_review_at, review_count, lapse_count) VALUES ($1, $2, $3, $4, 3, 2)`, pid, uid, id, due); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := pool.Exec(ctx, `INSERT INTO review_logs (id, plan_id, user_id, mistake_id, grade, reviewed_at) VALUES ($1, $2, $3, $4, 'REMEMBERED', now())`,
		uuid.New(), planOf[archID], uid, archID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `UPDATE mistakes SET archived_at = now() WHERE id = $1`, archID); err != nil {
		t.Fatal(err)
	}

	srv := server.NewReviewServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	queueIDs := func() map[string]bool {
		t.Helper()
		resp, err := srv.GetTodayQueue(sctx, &reviewv1.GetTodayQueueRequest{Limit: 50})
		if err != nil {
			t.Fatal(err)
		}
		out := map[string]bool{}
		for _, it := range resp.Items {
			out[it.MistakeId] = true
		}
		return out
	}
	if q := queueIDs(); !q[liveID.String()] || q[archID.String()] {
		t.Fatalf("归档错题应退出今日队列: %v", q)
	}

	// catch-up 不得改期归档错题的计划，保证取消归档后「按原计划」到期
	cfg := server.CatchUpConfig{Grace: 72 * time.Hour, DailyCap: 5, WindowDays: 7}
	if _, err := server.RunCatchUp(ctx, pool, cfg, time.Now(), nil); err != nil {
		t.Fatal(err)
	}
	var got time.Time
	var reviewCount, logs int
	if err := pool.QueryRow(ctx, `SELECT next_review_at, review_count FROM review_plans WHERE id=$1`, planOf[archID]).Scan(&got, &reviewCount); err != nil {
		t.Fatal(err)
	}
	if !got.Equal(due) || reviewCount != 3 {
		t.Fatalf("归档计划被改动: next=%v want %v review_count=%d", got, due, reviewCount)
	}
	_ = pool.QueryRow(ctx, `SELECT count(*) FROM review_logs WHERE mistake_id=$1`, archID).Scan(&logs)
	if logs != 1 {
		t.Fatalf("复习历史应保留: %d", logs)
	}

	// 取消归档：回到队列，且仍按原计划（next_review_at 早已到期）
	if _, err := pool.Exec(ctx, `UPDATE mistakes SET archived_at = NULL WHERE id = $1`, archID); err != nil {
		t.Fatal(err)
	}
	if q := queueIDs(); !q[archID.String()] {
		t.Fatalf("取消归档后应恢复到队列: %v", q)
	}
}
