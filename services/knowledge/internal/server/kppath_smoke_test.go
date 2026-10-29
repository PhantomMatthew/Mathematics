package server_test

// 冒烟测试：GetKpPaths 知识点路径（SMOKE_DATABASE_URL 启用，默认跳过）。
// 路径 = 学科名 / 祖先链 / 目标知识点；独立学科 91 命名空间防污染。

import (
	"context"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/server"
)

func TestGetKpPathsSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	// 命名空间隔离 + 幂等（同 TestKnowledgeSmoke 的学科 90 模式）
	if _, err := pool.Exec(ctx, `DELETE FROM knowledge_points WHERE subject_id = 91`); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (91, '路径测试学科') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	var l1, l2, l3 int64
	if err := pool.QueryRow(ctx,
		`INSERT INTO knowledge_points (subject_id, name, level) VALUES (91, '九年级', 1) RETURNING id`).Scan(&l1); err != nil {
		t.Fatal(err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO knowledge_points (subject_id, parent_id, name, level) VALUES (91, $1, '方程', 2) RETURNING id`, l1).Scan(&l2); err != nil {
		t.Fatal(err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO knowledge_points (subject_id, parent_id, name, level) VALUES (91, $1, '一元二次方程', 3) RETURNING id`, l2).Scan(&l3); err != nil {
		t.Fatal(err)
	}

	srv := server.NewKnowledgeServer(pool, fakeStats{})
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uuid.New()})
	resp, err := srv.GetKpPaths(sctx, &knowledgev1.GetKpPathsRequest{Ids: []int64{l3, l1, 999999}})
	if err != nil {
		t.Fatalf("GetKpPaths: %v", err)
	}
	if got := resp.Paths[l3]; got != "路径测试学科 / 九年级 / 方程 / 一元二次方程" {
		t.Fatalf("l3 路径错误: %q", got)
	}
	if got := resp.Paths[l1]; got != "路径测试学科 / 九年级" {
		t.Fatalf("l1 路径错误: %q", got)
	}
	if _, ok := resp.Paths[999999]; ok {
		t.Fatal("未知 kp 应跳过不出现在结果中")
	}
}
