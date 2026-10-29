package server_test

// 冒烟测试：GetTodayQueue 过滤已软删错题的计划（SMOKE_DATABASE_URL 启用，默认跳过）。
// 错题软删后其复习计划不应再出现在今日队列（计划行保留，复习历史不受影响）。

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

func TestTodayQueueExcludesSoftDeletedSmoke(t *testing.T) {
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

	aliveID := uuid.New()
	deletedID := uuid.New()
	for _, id := range []uuid.UUID{aliveID, deletedID} {
		if _, err := pool.Exec(ctx,
			`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`,
			id, uid); err != nil {
			t.Fatalf("insert mistake: %v", err)
		}
		if _, err := pool.Exec(ctx,
			`INSERT INTO review_plans (id, user_id, mistake_id, next_review_at) VALUES ($1, $2, $3, $4)`,
			uuid.New(), uid, id, time.Now().Add(-time.Hour)); err != nil {
			t.Fatalf("insert plan: %v", err)
		}
	}
	// 软删其中一条错题
	if _, err := pool.Exec(ctx, `UPDATE mistakes SET deleted_at = now() WHERE id = $1`, deletedID); err != nil {
		t.Fatalf("soft delete: %v", err)
	}

	srv := server.NewReviewServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	resp, err := srv.GetTodayQueue(sctx, &reviewv1.GetTodayQueueRequest{Limit: 10})
	if err != nil {
		t.Fatalf("GetTodayQueue: %v", err)
	}
	seenAlive, seenDeleted := false, false
	for _, it := range resp.Items {
		switch it.MistakeId {
		case aliveID.String():
			seenAlive = true
		case deletedID.String():
			seenDeleted = true
		}
	}
	if !seenAlive {
		t.Fatal("存活错题的到期计划应在队列中")
	}
	if seenDeleted {
		t.Fatal("已软删错题的计划不应出现在今日队列")
	}
}
