package server_test

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/services/export/internal/fontdl"
)

// smokeDSN 共享的冒烟测试 DSN 获取（未配置则跳过）。
func smokeDSN(t *testing.T) string {
	t.Helper()
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	return dsn
}

// cleanExportSmokeState 清场：共享冒烟库有历史测试滞留——未投递 outbox 事件会堵在
// relay 队首（按 occurred_at 顺序投递），滞留 PENDING 任务会被 ClaimExportJob 优先认领
// （按 created_at 最旧）。测试前一律结案，保证本测试的任务/事件被首个处理。
func cleanExportSmokeState(t *testing.T, pool *pgxpool.Pool) {
	t.Helper()
	ctx := context.Background()
	if _, err := pool.Exec(ctx, `UPDATE outbox_events SET published_at = now() WHERE published_at IS NULL`); err != nil {
		t.Fatalf("clean outbox: %v", err)
	}
	if _, err := pool.Exec(ctx,
		`UPDATE export_jobs SET status = 'FAILED', error = 'smoke 清场' WHERE status IN ('PENDING', 'RENDERING')`); err != nil {
		t.Fatalf("clean export_jobs: %v", err)
	}
}

// smokeFontPath 仓库内 CJK 字体路径，缺失时按 CDN 源下载（无网络等失败则跳过）。
func smokeFontPath(t *testing.T) string {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	root := filepath.Join(filepath.Dir(file), "..", "..", "..", "..")
	p := filepath.Join(root, fontdl.DefaultPath)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	if err := fontdl.Ensure(ctx, p); err != nil {
		t.Skipf("字体不可用: %v", err)
	}
	return p
}
