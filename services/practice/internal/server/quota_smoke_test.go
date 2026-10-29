package server_test

// 冒烟测试：生成日配额（SMOKE_DATABASE_URL 启用，默认跳过）。
// 限额 1 时第二次组卷必须 ResourceExhausted，且口径按 DB 当天计。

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

func TestDailyGenerateQuotaSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "9"+uid.String()[:10]); err != nil {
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

	srv := server.NewPracticeServer(pool, nil, server.WithDailyGenerateLimit(1))
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	req := &practicev1.CreatePracticeSetRequest{
		Source:     practicev1.PracticeSource_MANUAL,
		MistakeIds: []string{mistakeID.String()},
	}
	if _, err := srv.CreatePracticeSet(sctx, req); err != nil {
		t.Fatalf("首次组卷不应受限: %v", err)
	}
	_, err = srv.CreatePracticeSet(sctx, req)
	if status.Code(err) != codes.ResourceExhausted {
		t.Fatalf("第二次组卷应 ResourceExhausted, got %v", err)
	}

	// 限额 2 的服务实例不受已用 1 次影响（配置经 option 生效）
	srv2 := server.NewPracticeServer(pool, nil, server.WithDailyGenerateLimit(2))
	if _, err := srv2.CreatePracticeSet(sctx, req); err != nil {
		t.Fatalf("限额 2 应放行第 2 次: %v", err)
	}
}
