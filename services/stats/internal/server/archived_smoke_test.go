package server_test

// 冒烟测试：归档错题不计入总览统计；取消归档后恢复（SMOKE_DATABASE_URL 启用，默认跳过）。

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/stats/internal/server"
)

func TestOverviewExcludesArchivedSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "4"+uid.String()[:10]); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	ids := []uuid.UUID{uuid.New(), uuid.New(), uuid.New()}
	for _, id := range ids {
		if _, err := pool.Exec(ctx, `INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`, id, uid); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := pool.Exec(ctx, `UPDATE mistakes SET archived_at = now() WHERE id = $1`, ids[0]); err != nil {
		t.Fatal(err)
	}

	srv := server.NewStatsServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	total := func() int32 {
		t.Helper()
		ov, err := srv.GetOverview(sctx, &statsv1.GetOverviewRequest{})
		if err != nil {
			t.Fatal(err)
		}
		return ov.TotalMistakes
	}
	if got := total(); got != 2 {
		t.Fatalf("归档后 total = %d, want 2", got)
	}
	if _, err := pool.Exec(ctx, `UPDATE mistakes SET archived_at = NULL WHERE id = $1`, ids[0]); err != nil {
		t.Fatal(err)
	}
	if got := total(); got != 3 {
		t.Fatalf("取消归档后 total = %d, want 3", got)
	}
}
