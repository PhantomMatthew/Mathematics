package server_test

// 冒烟测试：今日新增配额口径（SMOKE_DATABASE_URL 启用，默认跳过）。
// NewQuota = 日配额 - 今天已建计划数（proto: 今日新错题配额剩余）。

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

func TestNewQuotaSmoke(t *testing.T) {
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
	// 今天建 3 个计划 + 昨天建 1 个（昨天的不计入口径）
	for i := 0; i < 4; i++ {
		mistakeID := uuid.New()
		if _, err := pool.Exec(ctx,
			`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`,
			mistakeID, uid); err != nil {
			t.Fatalf("insert mistake: %v", err)
		}
		createdAt := time.Now()
		if i == 3 {
			createdAt = createdAt.AddDate(0, 0, -1)
		}
		if _, err := pool.Exec(ctx,
			`INSERT INTO review_plans (id, user_id, mistake_id, next_review_at, created_at)
			 VALUES ($1, $2, $3, $4, $5)`,
			uuid.New(), uid, mistakeID, time.Now().AddDate(0, 0, 1), createdAt); err != nil {
			t.Fatalf("insert plan: %v", err)
		}
	}

	srv := server.NewReviewServer(pool, server.WithNewQuota(20))
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	resp, err := srv.GetTodayQueue(sctx, &reviewv1.GetTodayQueueRequest{Limit: 10})
	if err != nil {
		t.Fatalf("GetTodayQueue: %v", err)
	}
	if resp.NewQuota != 17 {
		t.Fatalf("NewQuota = %d, want 17（20 - 今日 3，昨日不计）", resp.NewQuota)
	}
}
