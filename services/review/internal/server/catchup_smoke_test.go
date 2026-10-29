package server_test

// 冒烟测试：漏复习补偿（SMOKE_DATABASE_URL 启用，默认跳过）。
// 长期逾期计划按日上限分摊进窗口；重复运行幂等；sync_seq 随改期刷新；SRS 状态不变。

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/services/review/internal/server"
)

func TestCatchUpSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "8"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	const missed = 5
	for i := 0; i < missed; i++ {
		mid := uuid.New()
		if _, err := pool.Exec(ctx,
			`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`, mid, uid); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx,
			`INSERT INTO review_plans (user_id, mistake_id, next_review_at, interval_days, review_count)
			 VALUES ($1, $2, $3, 6, 4)`, uid, mid, now.AddDate(0, 0, -20-i)); err != nil {
			t.Fatal(err)
		}
	}
	var seqBefore int64
	if err := pool.QueryRow(ctx, `SELECT max(sync_seq) FROM review_plans WHERE user_id=$1`, uid).Scan(&seqBefore); err != nil {
		t.Fatal(err)
	}

	cfg := server.CatchUpConfig{Grace: 72 * time.Hour, DailyCap: 2, WindowDays: 7}
	if _, err := server.RunCatchUp(ctx, pool, cfg, now, nil); err != nil {
		t.Fatalf("RunCatchUp: %v", err)
	}
	var dueNow, overdue int
	var minSeq int64
	var interval float64
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FILTER (WHERE next_review_at <= now()),
		        count(*) FILTER (WHERE next_review_at < now() - interval '3 days'),
		        min(sync_seq), min(interval_days)
		 FROM review_plans WHERE user_id=$1`, uid).Scan(&dueNow, &overdue, &minSeq, &interval); err != nil {
		t.Fatal(err)
	}
	if dueNow != 2 || overdue != 0 {
		t.Fatalf("due today = %d overdue = %d, want 2 / 0（日上限 2）", dueNow, overdue)
	}
	if minSeq <= seqBefore || interval != 6 {
		t.Fatalf("sync_seq 应刷新且 SRS 状态不变: minSeq=%d before=%d interval=%v", minSeq, seqBefore, interval)
	}

	var seqMid int64
	if err := pool.QueryRow(ctx, `SELECT max(sync_seq) FROM review_plans WHERE user_id=$1`, uid).Scan(&seqMid); err != nil {
		t.Fatal(err)
	}
	if _, err := server.RunCatchUp(ctx, pool, cfg, now, nil); err != nil {
		t.Fatal(err)
	}
	var seqAfter int64
	if err := pool.QueryRow(ctx, `SELECT max(sync_seq) FROM review_plans WHERE user_id=$1`, uid).Scan(&seqAfter); err != nil {
		t.Fatal(err)
	}
	if seqAfter != seqMid {
		t.Fatalf("重复运行应幂等（不再改期/刷新 sync_seq）: %d -> %d", seqMid, seqAfter)
	}
}
