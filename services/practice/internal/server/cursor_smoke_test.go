package server_test

// 冒烟测试：套卷列表 cursor 分页（SMOKE_DATABASE_URL 启用，默认跳过）。

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

func TestListPracticeSetsCursorSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "1"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	// 3 套卷，created_at 明确错开（最新 → 最旧为 set3 set2 set1）
	ids := make([]uuid.UUID, 3)
	for i := 0; i < 3; i++ {
		if err := pool.QueryRow(ctx,
			`INSERT INTO practice_sets (user_id, source, total_count, created_at) VALUES ($1, 'MANUAL', 1, $2) RETURNING id`,
			uid, time.Now().Add(time.Duration(i-3)*time.Hour)).Scan(&ids[i]); err != nil {
			t.Fatalf("insert set: %v", err)
		}
	}

	srv := server.NewPracticeServer(pool, nil)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// 第 1 页：limit 2 → 最新 2 条 + next_cursor
	p1, err := srv.ListPracticeSets(sctx, &practicev1.ListPracticeSetsRequest{
		Page: &commonv1.PageRequest{Limit: 2},
	})
	if err != nil {
		t.Fatalf("page1: %v", err)
	}
	if len(p1.Items) != 2 || p1.Page.NextCursor == "" {
		t.Fatalf("page1 应 2 条且有 next_cursor: %d 条 cursor=%q", len(p1.Items), p1.Page.NextCursor)
	}
	if p1.Items[0].Id != ids[2].String() || p1.Items[1].Id != ids[1].String() {
		t.Fatalf("page1 顺序应为最新在前: %v", p1.Items)
	}

	// 第 2 页：最旧 1 条，无 next_cursor
	p2, err := srv.ListPracticeSets(sctx, &practicev1.ListPracticeSetsRequest{
		Page: &commonv1.PageRequest{Limit: 2, Cursor: p1.Page.NextCursor},
	})
	if err != nil {
		t.Fatalf("page2: %v", err)
	}
	if len(p2.Items) != 1 || p2.Items[0].Id != ids[0].String() {
		t.Fatalf("page2 应为最旧 1 条: %v", p2.Items)
	}
	if p2.Page.NextCursor != "" {
		t.Fatalf("page2 不应有 next_cursor: %q", p2.Page.NextCursor)
	}

	// 坏游标 → InvalidArgument
	if _, err := srv.ListPracticeSets(sctx, &practicev1.ListPracticeSetsRequest{
		Page: &commonv1.PageRequest{Cursor: "not-a-cursor"},
	}); err == nil {
		t.Fatal("坏游标应报错")
	}
}
