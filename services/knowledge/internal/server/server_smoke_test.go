package server_test

// 冒烟测试：知识体系（SMOKE_DATABASE_URL 启用，默认跳过）。
// 数据：三层树 + 两条前置边（平方根→一元二次方程←因式分解，方程→二次函数）。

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

type fakeStats struct {
	data map[int64]server.KpStat
}

func (f fakeStats) GetKpStats(context.Context, int32, []int64) (map[int64]server.KpStat, error) {
	return f.data, nil
}

func TestKnowledgeSmoke(t *testing.T) {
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

	// catalog pull 断言依赖全局 catalog_meta.version 稳定，与改 catalog 全局状态的冒烟互斥
	catalogLock(t, ctx, pool)

	uid := uuid.New()
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// ---- 造数据（幂等） ----
	// 命名空间隔离：专用学科 90。subject 1 是所有冒烟测试共享的全局命名空间，
	// 其他包（stats/ocr/notification 等）会往里插知识点，树断言会互相污染。
	if _, err := pool.Exec(ctx, `DELETE FROM knowledge_edges
		WHERE from_kp IN (SELECT id FROM knowledge_points WHERE subject_id = 90)
		   OR to_kp IN (SELECT id FROM knowledge_points WHERE subject_id = 90)`); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `DELETE FROM knowledge_points WHERE subject_id = 90`); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (90, '测试学科') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	// 树：9年级 → 方程章 → 知识点
	var ch9, secEq, secFunc int64
	err = pool.QueryRow(ctx, `INSERT INTO knowledge_points (subject_id, name, level, sort_order)
		VALUES (90, '九年级', 1, 30) RETURNING id`).Scan(&ch9)
	if err != nil {
		t.Fatal(err)
	}
	err = pool.QueryRow(ctx, `INSERT INTO knowledge_points (subject_id, parent_id, name, level, sort_order)
		VALUES (90, $1, '一元二次方程', 2, 20) RETURNING id`, ch9).Scan(&secEq)
	if err != nil {
		t.Fatal(err)
	}
	err = pool.QueryRow(ctx, `INSERT INTO knowledge_points (subject_id, parent_id, name, level, sort_order)
		VALUES (90, $1, '二次函数', 2, 30) RETURNING id`, ch9).Scan(&secFunc)
	if err != nil {
		t.Fatal(err)
	}
	var kpSqrt, kpFactor, kpEq, kpFunc int64
	for _, row := range []struct {
		parent int64
		name   string
		dst    *int64
	}{
		{ch9, "平方根", &kpSqrt}, // 简化：直接挂年级下，测试不关心层级归属
		{ch9, "因式分解", &kpFactor},
		{secEq, "一元二次方程", &kpEq},
		{secFunc, "二次函数的图象与性质", &kpFunc},
	} {
		err = pool.QueryRow(ctx, `INSERT INTO knowledge_points (subject_id, parent_id, name, level, sort_order)
			VALUES (90, $1, $2, 3, 10) RETURNING id`, row.parent, row.name).Scan(row.dst)
		if err != nil {
			t.Fatal(err)
		}
	}
	for _, e := range []struct{ from, to int64 }{
		{kpSqrt, kpEq}, {kpFactor, kpEq}, {kpEq, kpFunc},
	} {
		if _, err := pool.Exec(ctx, `INSERT INTO knowledge_edges (from_kp, to_kp, type, weight, reviewed)
			VALUES ($1, $2, 'PREREQUISITE', 1.0, true)`, e.from, e.to); err != nil {
			t.Fatal(err)
		}
	}
	// catalog 版本
	if _, err := pool.Exec(ctx, `INSERT INTO catalog_meta (id, version) VALUES (1, 1)
		ON CONFLICT (id) DO NOTHING`); err != nil {
		t.Fatal(err)
	}

	// 染色数据：平方根薄弱（2 错题全未掌握）、因式分解有错题已掌握
	stats := fakeStats{data: map[int64]server.KpStat{
		kpSqrt:   {MistakeCount: 2, UnmasteredCount: 2},
		kpFactor: {MistakeCount: 1, UnmasteredCount: 0},
		kpEq:     {MistakeCount: 3, UnmasteredCount: 2},
	}}

	srv := server.NewKnowledgeServer(pool, stats)

	// 1. 前置链：一元二次方程 → 应含平方根与因式分解
	lineage, err := srv.GetLineage(sctx, &knowledgev1.GetLineageRequest{Id: kpEq, Direction: "both"})
	if err != nil {
		t.Fatalf("GetLineage: %v", err)
	}
	if len(lineage.PrereqChain) != 2 {
		t.Fatalf("前置链应 2 个节点, got %d", len(lineage.PrereqChain))
	}
	if len(lineage.Successors) != 1 || lineage.Successors[0].Kp.Id != kpFunc {
		t.Fatalf("后继应为二次函数, got %+v", lineage.Successors)
	}
	// 染色：平方根应标 WEAK
	for _, n := range lineage.PrereqChain {
		if n.Kp.Id == kpSqrt && n.MyStatus != knowledgev1.OverlayStatus_WEAK {
			t.Errorf("平方根应为 WEAK, got %v", n.MyStatus)
		}
	}

	// 2. 诊断：一元二次方程的薄弱前置 = 平方根（因式分解无未掌握，不出现）
	diag, err := srv.GetDiagnosis(sctx, &knowledgev1.GetDiagnosisRequest{Id: kpEq})
	if err != nil {
		t.Fatalf("GetDiagnosis: %v", err)
	}
	if len(diag.WeakPrereqs) != 1 || diag.WeakPrereqs[0].Kp.Id != kpSqrt {
		t.Fatalf("薄弱前置应为平方根, got %+v", diag.WeakPrereqs)
	}
	if diag.Advice == "" {
		t.Error("应生成补强建议")
	}

	// 3. 树：九年级根节点聚合染色（子树含 WEAK → 根也 WEAK）
	tree, err := srv.GetTree(sctx, &knowledgev1.GetTreeRequest{SubjectId: 90})
	if err != nil {
		t.Fatalf("GetTree: %v", err)
	}
	if len(tree.Nodes) != 1 || tree.Nodes[0].Kp.Name != "九年级" {
		t.Fatalf("树根错误: %+v", tree.Nodes)
	}
	root := tree.Nodes[0]
	if root.Overlay.MistakeCount != 6 {
		t.Errorf("根节点聚合计数 = %d, want 6", root.Overlay.MistakeCount)
	}
	if root.Overlay.Status != knowledgev1.OverlayStatus_WEAK {
		t.Errorf("根节点状态应为 WEAK（冒泡）, got %v", root.Overlay.Status)
	}

	// 4. catalog 同步：老版本 → 全量快照；当前版本 → 无更新
	pull, err := srv.CatalogPull(sctx, &knowledgev1.CatalogPullRequest{Version: 0})
	if err != nil {
		t.Fatalf("CatalogPull: %v", err)
	}
	if !pull.FullSnapshot || len(pull.Payload) == 0 {
		t.Fatal("应返回全量快照")
	}
	pull2, err := srv.CatalogPull(sctx, &knowledgev1.CatalogPullRequest{Version: pull.Version})
	if err != nil {
		t.Fatal(err)
	}
	if pull2.FullSnapshot {
		t.Error("版本已最新时不应再发快照")
	}
}
