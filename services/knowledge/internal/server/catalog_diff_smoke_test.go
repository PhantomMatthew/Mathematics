package server_test

// 冒烟测试：catalog 增量 diff（SMOKE_DATABASE_URL 启用，默认跳过；依赖迁移 000014）。
// 命名空间隔离：专用学科 id 91；catalog_meta.version 与 catalog_changes 是全局状态，
// 与其他改 catalog 的冒烟测试（seedctl apply/prune）经 pg advisory lock 串行化。

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/server"
)

// catalogLockKey 所有改 catalog 全局状态（catalog_meta.version / catalog_changes）
// 的冒烟测试共用同一把 advisory lock，避免跨包并发互相污染版本号。
const catalogLockKey = 928374001

// catalogLock 持有 advisory lock 直到测试结束（含 t.Cleanup 里注册的清理）。
// 用独立连接而非 pool.Acquire：pool.Close 会阻塞直到所有连接归还，
// 若锁连接来自 pool 且 pool.Close 先执行会死锁。
func catalogLock(t *testing.T, ctx context.Context, pool *pgxpool.Pool) {
	t.Helper()
	conn, err := pgx.Connect(ctx, pool.Config().ConnString())
	if err != nil {
		t.Fatalf("lock conn: %v", err)
	}
	if _, err := conn.Exec(ctx, `SELECT pg_advisory_lock($1)`, catalogLockKey); err != nil {
		conn.Close(ctx)
		t.Fatalf("advisory lock: %v", err)
	}
	t.Cleanup(func() {
		// 连接关闭即释放 session 级锁；显式 unlock 只是尽早归还
		if _, err := conn.Exec(ctx, `SELECT pg_advisory_unlock($1)`, catalogLockKey); err != nil {
			t.Errorf("advisory unlock: %v", err)
		}
		conn.Close(ctx)
	})
}

// requireCatalogChanges 000014 schema 探测：表不存在（库未补迁）则跳过。
func requireCatalogChanges(t *testing.T, ctx context.Context, pool *pgxpool.Pool) {
	t.Helper()
	var reg *string
	if err := pool.QueryRow(ctx, `SELECT to_regclass('catalog_changes')::text`).Scan(&reg); err != nil {
		t.Fatalf("probe catalog_changes: %v", err)
	}
	if reg == nil {
		t.Skip("catalog_changes 不存在（迁移 000014 未应用），跳过增量 diff 冒烟")
	}
}

const catalogDiffSubjectID = 91

func TestCatalogDiffSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	t.Cleanup(pool.Close)

	catalogLock(t, ctx, pool)
	requireCatalogChanges(t, ctx, pool)

	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uuid.New()})
	srv := server.NewKnowledgeServer(pool, fakeStats{})

	// ---- 造数据：学科 91 + 两个知识点 + 一条已审核边 ----
	clean := func() {
		if _, err := pool.Exec(ctx, `DELETE FROM catalog_changes WHERE entity_id IN
			(SELECT id::text FROM knowledge_points WHERE subject_id = $1)
			OR entity_id IN (SELECT id::text FROM knowledge_edges WHERE from_kp IN
				(SELECT id FROM knowledge_points WHERE subject_id = $1)
				OR to_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1))
			OR (entity_type = 'subject' AND entity_id = $2)`, catalogDiffSubjectID, fmt.Sprint(catalogDiffSubjectID)); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM knowledge_edges
			WHERE from_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)
			   OR to_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)`, catalogDiffSubjectID); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM knowledge_points WHERE subject_id = $1`, catalogDiffSubjectID); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM curricula WHERE subject_id = $1`, catalogDiffSubjectID); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM subjects WHERE id = $1`, catalogDiffSubjectID); err != nil {
			t.Fatal(err)
		}
	}
	clean()
	t.Cleanup(clean)

	if _, err := pool.Exec(ctx,
		`INSERT INTO subjects (id, name) VALUES ($1, 'catalog-diff-smoke')`, catalogDiffSubjectID); err != nil {
		t.Fatal(err)
	}
	var p1, p2, e1 int64
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points (subject_id, name, level, sort_order)
		VALUES ($1, 'diff知识点一', 1, 10) RETURNING id`, catalogDiffSubjectID).Scan(&p1); err != nil {
		t.Fatal(err)
	}
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points (subject_id, name, level, sort_order)
		VALUES ($1, 'diff知识点二', 1, 20) RETURNING id`, catalogDiffSubjectID).Scan(&p2); err != nil {
		t.Fatal(err)
	}
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_edges (from_kp, to_kp, type, weight, reviewed)
		VALUES ($1, $2, 'PREREQUISITE', 1.0, true) RETURNING id`, p1, p2).Scan(&e1); err != nil {
		t.Fatal(err)
	}

	// ---- 手工构造变更日志：版本 V+1 / V+2（V = 当前 catalog 版本），版本号推进到 V+2 ----
	var v0 int64
	if err := pool.QueryRow(ctx, `SELECT version FROM catalog_meta WHERE id = 1`).Scan(&v0); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `UPDATE catalog_meta SET version = $1 WHERE id = 1`, v0+2); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := pool.Exec(ctx, `UPDATE catalog_meta SET version = $1 WHERE id = 1`, v0); err != nil {
			t.Errorf("restore catalog version: %v", err)
		}
	})

	// id 走序列自增，插入顺序即 id 升序（同版本多行「id 大者胜」靠它保证）
	logChange := func(version int64, entityType, entityID, op string) {
		t.Helper()
		if _, err := pool.Exec(ctx,
			`INSERT INTO catalog_changes (version, entity_type, entity_id, op) VALUES ($1, $2, $3, $4)`,
			version, entityType, entityID, op); err != nil {
			t.Fatal(err)
		}
	}
	// V+1：学科、p1、p2 各一次 upsert
	logChange(v0+1, "subject", fmt.Sprint(catalogDiffSubjectID), "upsert")
	logChange(v0+1, "knowledge_point", fmt.Sprint(p1), "upsert")
	logChange(v0+1, "knowledge_point", fmt.Sprint(p2), "upsert")
	// V+2：p1 同版本先 upsert 后 delete（id 大者胜 = 最终态 delete）、p2 跨版本 delete、e1 upsert
	logChange(v0+2, "knowledge_point", fmt.Sprint(p1), "upsert")
	logChange(v0+2, "knowledge_point", fmt.Sprint(p1), "delete")
	logChange(v0+2, "knowledge_point", fmt.Sprint(p2), "delete")
	logChange(v0+2, "knowledge_edge", fmt.Sprint(e1), "upsert")

	type pullChange struct {
		EntityType string          `json:"entity_type"`
		EntityID   string          `json:"entity_id"`
		Op         string          `json:"op"`
		Payload    json.RawMessage `json:"payload"`
	}
	pullDiff := func(version int64) (bool, []pullChange) {
		t.Helper()
		resp, err := srv.CatalogPull(sctx, &knowledgev1.CatalogPullRequest{Version: version})
		if err != nil {
			t.Fatalf("CatalogPull(%d): %v", version, err)
		}
		if !resp.FullSnapshot && len(resp.Payload) == 0 {
			t.Fatalf("CatalogPull(%d): 既非快照也无 diff", version)
		}
		if resp.FullSnapshot {
			return true, nil
		}
		var body struct {
			Changes []pullChange `json:"changes"`
		}
		if err := json.Unmarshal(resp.Payload, &body); err != nil {
			t.Fatalf("diff payload 解析: %v", err)
		}
		return false, body.Changes
	}
	assertChanges := func(version int64, want []pullChange) []pullChange {
		t.Helper()
		full, got := pullDiff(version)
		if full {
			t.Fatalf("CatalogPull(%d) 应下发 diff 而非全量快照", version)
		}
		if len(got) != len(want) {
			t.Fatalf("CatalogPull(%d) changes = %+v, want %d 条", version, got, len(want))
		}
		for i, w := range want {
			if got[i].EntityType != w.EntityType || got[i].EntityID != w.EntityID || got[i].Op != w.Op {
				t.Fatalf("CatalogPull(%d) changes[%d] = %+v, want %+v", version, i, got[i], w)
			}
		}
		return got
	}

	// ---- 1. 中间版本只拿 diff：subject upsert + p1/p2 delete（最终态）+ e1 upsert ----
	got := assertChanges(v0, []pullChange{
		{EntityType: "subject", EntityID: fmt.Sprint(catalogDiffSubjectID), Op: "upsert"},
		{EntityType: "knowledge_point", EntityID: fmt.Sprint(p1), Op: "delete"},
		{EntityType: "knowledge_point", EntityID: fmt.Sprint(p2), Op: "delete"},
		{EntityType: "knowledge_edge", EntityID: fmt.Sprint(e1), Op: "upsert"},
	})
	// upsert 带 payload（与快照同形状），delete 不带
	if len(got[0].Payload) == 0 || len(got[3].Payload) == 0 {
		t.Fatalf("upsert 应带 payload: %+v", got)
	}
	if len(got[1].Payload) != 0 || len(got[2].Payload) != 0 {
		t.Fatalf("delete 不应带 payload: %+v", got)
	}
	var ep map[string]any
	if err := json.Unmarshal(got[3].Payload, &ep); err != nil || ep["id"].(float64) != float64(e1) {
		t.Fatalf("edge payload 不符: %s", got[3].Payload)
	}

	// ---- 2. 只落后一个版本：仅 (V+1, V+2] 的变更 ----
	assertChanges(v0+1, []pullChange{
		{EntityType: "knowledge_point", EntityID: fmt.Sprint(p1), Op: "delete"},
		{EntityType: "knowledge_point", EntityID: fmt.Sprint(p2), Op: "delete"},
		{EntityType: "knowledge_edge", EntityID: fmt.Sprint(e1), Op: "upsert"},
	})

	// ---- 3. version=0（新设备）恒走全量快照 ----
	if full, _ := pullDiff(0); !full {
		t.Fatal("version=0 应返回全量快照")
	}

	// ---- 4. 日志断层（裁掉 V+1）→ 回退全量快照 ----
	if _, err := pool.Exec(ctx, `DELETE FROM catalog_changes WHERE version = $1`, v0+1); err != nil {
		t.Fatal(err)
	}
	if full, _ := pullDiff(v0); !full {
		t.Fatal("日志断层应回退全量快照")
	}
	// V+1 之后的窗口仍完整：(V+1, V+2] 不受影响
	assertChanges(v0+1, []pullChange{
		{EntityType: "knowledge_point", EntityID: fmt.Sprint(p1), Op: "delete"},
		{EntityType: "knowledge_point", EntityID: fmt.Sprint(p2), Op: "delete"},
		{EntityType: "knowledge_edge", EntityID: fmt.Sprint(e1), Op: "upsert"},
	})

	// ---- 5. 版本已最新：空 payload + ETag 语义不变 ----
	resp, err := srv.CatalogPull(sctx, &knowledgev1.CatalogPullRequest{Version: v0 + 2})
	if err != nil {
		t.Fatal(err)
	}
	if resp.FullSnapshot || len(resp.Payload) != 0 {
		t.Fatal("版本已最新时应空变更")
	}
	if resp.Etag != fmt.Sprintf(`"catalog-v%d"`, v0+2) {
		t.Fatalf("ETag = %q", resp.Etag)
	}
}
