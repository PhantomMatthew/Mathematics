// 冒烟测试：seedctl diff/apply（SMOKE_DATABASE_URL 启用，默认跳过）。
// 命名空间隔离：专用学科 id 92（subject name seedctl-smoke），开头与结尾均清理，不污染共享库。
package seed_test

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/cmd/seedctl/internal/seed"
)

const smokeSubjectID = 92

// catalogLockKey 与 services/knowledge 的 catalog 冒烟共用同一把 advisory lock：
// catalog_meta.version / catalog_changes 是全局状态，跨包并发会互相污染版本号。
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
		t.Skip("catalog_changes 不存在（迁移 000014 未应用），跳过")
	}
}

// countChanges 某 catalog 版本下的变更日志行数（可按 op 过滤，空串 = 全部）。
func countChanges(t *testing.T, ctx context.Context, pool *pgxpool.Pool, version int64, op string) int {
	t.Helper()
	var n int
	if err := pool.QueryRow(ctx,
		`SELECT COUNT(*) FROM catalog_changes WHERE version = $1 AND ($2 = '' OR op = $2)`,
		version, op).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// writeSmokeSeed 在 dir 下生成冒烟用种子文件（point1Name 可变，用于制造「变更」场景）。
func writeSmokeSeed(t *testing.T, dir, point1Name string) {
	t.Helper()
	kp := fmt.Sprintf(`# 冒烟测试知识点（学科 92 命名空间）
subject: seedctl-smoke
curriculum: smoke
points:
  - code: smoke.92
    name: 冒烟年级
    level: 1
    sort_order: 10
  - code: smoke.92.1
    name: 冒烟章
    level: 2
    parent: smoke.92
    sort_order: 10
  - code: smoke.92.1.1
    name: %s
    level: 3
    parent: smoke.92.1
    grade_range: [9, 9]
    sort_order: 10
    summary: 冒烟测试知识点一。
    detail:
      formulas:
        - "a^2 + b^2 = c^2"
  - code: smoke.92.1.2
    name: 冒烟知识点二
    level: 3
    parent: smoke.92.1
    grade_range: [9, 9]
    sort_order: 20
    summary: 冒烟测试知识点二。
`, point1Name)
	if err := os.WriteFile(filepath.Join(dir, "kp-smoke.yaml"), []byte(kp), 0o644); err != nil {
		t.Fatal(err)
	}
	edges := `edges:
  - from: smoke.92.1.1
    to: smoke.92.1.2
    type: PREREQUISITE
    weight: 0.9
    source: MANUAL
    reviewed_by: smoke
`
	if err := os.WriteFile(filepath.Join(dir, "edges.yaml"), []byte(edges), 0o644); err != nil {
		t.Fatal(err)
	}
}

func cleanSmokeNamespace(t *testing.T, ctx context.Context, pool *pgxpool.Pool) {
	t.Helper()
	if _, err := pool.Exec(ctx, `DELETE FROM knowledge_edges
		WHERE from_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)
		   OR to_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)`, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `DELETE FROM kp_mappings
		WHERE from_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)
		   OR to_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)`, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `DELETE FROM knowledge_points WHERE subject_id = $1`, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `DELETE FROM user_curricula WHERE subject_id = $1`, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `DELETE FROM curricula WHERE subject_id = $1`, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `DELETE FROM subjects WHERE id = $1`, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
}

func catalogVersion(t *testing.T, ctx context.Context, pool *pgxpool.Pool) int64 {
	t.Helper()
	var v int64
	if err := pool.QueryRow(ctx, `SELECT version FROM catalog_meta WHERE id = 1`).Scan(&v); err != nil {
		t.Fatal(err)
	}
	return v
}

func loadSmokeDataset(t *testing.T, dir string) *seed.Dataset {
	t.Helper()
	result, err := seed.Validate(dir)
	if err != nil || len(result.Errors) > 0 {
		t.Fatalf("validate: err=%v errors=%v", err, result.Errors)
	}
	ds, err := seed.Load(dir)
	if err != nil {
		t.Fatalf("load: %v", err)
	}
	return ds
}

func TestSeedctlDiffApplySmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	// t.Cleanup 后进先出：先注册关池，后注册的数据清理会在关池前执行
	t.Cleanup(pool.Close)

	// apply 会推进全局 catalog_meta.version 并写 catalog_changes，与其他 catalog 冒烟互斥
	catalogLock(t, ctx, pool)
	requireCatalogChanges(t, ctx, pool)

	// 开头清理命名空间（结束时再清一次，不污染共享库）
	cleanSmokeNamespace(t, ctx, pool)
	t.Cleanup(func() { cleanSmokeNamespace(t, ctx, pool) })
	if _, err := pool.Exec(ctx,
		`INSERT INTO subjects (id, name) VALUES ($1, 'seedctl-smoke')`, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO catalog_meta (id, version) VALUES (1, 1) ON CONFLICT (id) DO NOTHING`); err != nil {
		t.Fatal(err)
	}

	dir := t.TempDir()
	writeSmokeSeed(t, dir, "冒烟知识点一")

	// ---- 1. 首次 apply：全部新增，版本 +1 ----
	v0 := catalogVersion(t, ctx, pool)
	sum, err := seed.Apply(ctx, pool, loadSmokeDataset(t, dir), false)
	if err != nil {
		t.Fatalf("apply #1: %v", err)
	}
	if sum.PointsAdded != 4 || sum.EdgesAdded != 1 || sum.PointsUpdated != 0 || sum.EdgesUpdated != 0 {
		t.Fatalf("首次 apply 应 4 点 1 边全新增, got %+v", sum)
	}
	if !sum.VersionBumped || sum.Version != v0+1 {
		t.Fatalf("版本应推进到 %d, got bumped=%v version=%d", v0+1, sum.VersionBumped, sum.Version)
	}
	// 变更日志同事务落库：1 课程体系 + 4 点 + 1 边 = 6 条 upsert，记在新版本号下
	if sum.ChangesLogged != 6 {
		t.Fatalf("应记录 6 条变更日志, got %d", sum.ChangesLogged)
	}
	if n := countChanges(t, ctx, pool, v0+1, ""); n != 6 {
		t.Fatalf("版本 %d 下应有 6 条变更日志, got %d", v0+1, n)
	}
	if n := countChanges(t, ctx, pool, v0+1, "upsert"); n != 6 {
		t.Fatalf("首次 apply 应全部 upsert, got %d", n)
	}

	// ---- 2. apply 后 diff 应全 clean ----
	d, err := seed.Diff(ctx, pool, loadSmokeDataset(t, dir))
	if err != nil {
		t.Fatalf("diff after apply: %v", err)
	}
	if !d.Clean() {
		t.Fatalf("apply 后应 CLEAN:\n%s", d.Report())
	}
	if d.CleanPoints != 4 || d.CleanEdges != 1 {
		t.Fatalf("一致计数错误: %+v", d)
	}

	// ---- 3. 重复 apply：全部跳过，版本不空转（幂等） ----
	sum, err = seed.Apply(ctx, pool, loadSmokeDataset(t, dir), false)
	if err != nil {
		t.Fatalf("apply #2: %v", err)
	}
	if sum.PointsSkipped != 4 || sum.EdgesSkipped != 1 {
		t.Fatalf("重复 apply 应全部跳过, got %+v", sum)
	}
	if sum.VersionBumped {
		t.Fatal("无变更不应推进 catalog 版本")
	}
	if v := catalogVersion(t, ctx, pool); v != v0+1 {
		t.Fatalf("版本不应变化, got %d", v)
	}

	// ---- 4. 改一条知识点名称：diff 报变更，apply 更新并推进版本 ----
	writeSmokeSeed(t, dir, "冒烟知识点一（改）")
	d, err = seed.Diff(ctx, pool, loadSmokeDataset(t, dir))
	if err != nil {
		t.Fatal(err)
	}
	if len(d.ChangedPoints) != 1 || d.ChangedPoints[0].Key != "smoke.92.1.1" {
		t.Fatalf("应报 smoke.92.1.1 变更:\n%s", d.Report())
	}
	sum, err = seed.Apply(ctx, pool, loadSmokeDataset(t, dir), false)
	if err != nil {
		t.Fatalf("apply #3: %v", err)
	}
	if sum.PointsUpdated != 1 || sum.PointsSkipped != 3 || !sum.VersionBumped {
		t.Fatalf("应更新 1 跳过 3 且推进版本, got %+v", sum)
	}
	// 变更日志：仅被改的知识点 1 条 upsert，entity_id 指向该点
	if sum.ChangesLogged != 1 || countChanges(t, ctx, pool, sum.Version, "") != 1 {
		t.Fatalf("apply #3 应记 1 条变更日志, got %+v", sum)
	}
	var logEntityID string
	if err := pool.QueryRow(ctx,
		`SELECT entity_id FROM catalog_changes WHERE version = $1`, sum.Version).Scan(&logEntityID); err != nil {
		t.Fatal(err)
	}
	var wantID string
	if err := pool.QueryRow(ctx,
		`SELECT id::text FROM knowledge_points WHERE code = 'smoke.92.1.1'`).Scan(&wantID); err != nil {
		t.Fatal(err)
	}
	if logEntityID != wantID {
		t.Fatalf("变更日志 entity_id = %s, want %s", logEntityID, wantID)
	}

	// ---- 5. 库中残留：diff 单列「仅库中存在」，默认 apply 不删，--prune 才删 ----
	if _, err := pool.Exec(ctx, `INSERT INTO knowledge_points (code, subject_id, name, level, sort_order)
		VALUES ('smoke.92.stray', $1, '残留知识点', 1, 99)`, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
	d, err = seed.Diff(ctx, pool, loadSmokeDataset(t, dir))
	if err != nil {
		t.Fatal(err)
	}
	if len(d.OrphanPoints) != 1 || d.OrphanPoints[0].Key != "smoke.92.stray" {
		t.Fatalf("应报 smoke.92.stray 仅库中存在:\n%s", d.Report())
	}
	sum, err = seed.Apply(ctx, pool, loadSmokeDataset(t, dir), false)
	if err != nil {
		t.Fatalf("apply #4 (no prune): %v", err)
	}
	if sum.PointsDeleted != 0 {
		t.Fatalf("默认 apply 不应删除, got %+v", sum)
	}
	var exists bool
	if err := pool.QueryRow(ctx,
		`SELECT EXISTS(SELECT 1 FROM knowledge_points WHERE code = 'smoke.92.stray')`).Scan(&exists); err != nil {
		t.Fatal(err)
	}
	if !exists {
		t.Fatal("默认 apply 后残留知识点应仍在")
	}

	sum, err = seed.Apply(ctx, pool, loadSmokeDataset(t, dir), true)
	if err != nil {
		t.Fatalf("apply #5 (--prune): %v", err)
	}
	if sum.PointsDeleted != 1 || !sum.VersionBumped {
		t.Fatalf("--prune 应删除 1 且推进版本, got %+v", sum)
	}
	// 变更日志：残留点 1 条 delete（无指向它的边）
	if sum.ChangesLogged != 1 || countChanges(t, ctx, pool, sum.Version, "delete") != 1 {
		t.Fatalf("--prune 应记 1 条 delete 变更日志, got %+v", sum)
	}
	if err := pool.QueryRow(ctx,
		`SELECT EXISTS(SELECT 1 FROM knowledge_points WHERE code = 'smoke.92.stray')`).Scan(&exists); err != nil {
		t.Fatal(err)
	}
	if exists {
		t.Fatal("--prune 后残留知识点应被删除")
	}

	// ---- 6. 最终 diff 全 clean ----
	d, err = seed.Diff(ctx, pool, loadSmokeDataset(t, dir))
	if err != nil {
		t.Fatal(err)
	}
	if !d.Clean() {
		t.Fatalf("最终应 CLEAN:\n%s", d.Report())
	}
}

// TestSeedctlApplyCreateSubjectSmoke --create-subject 新建的学科也记入变更日志
// （subject upsert，客户端靠它拿到新学科）。
func TestSeedctlApplyCreateSubjectSmoke(t *testing.T) {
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

	const name = "seedctl-newsub" // subjects.name VARCHAR(20) 上限
	clean := func() {
		if _, err := pool.Exec(ctx, `DELETE FROM catalog_changes WHERE entity_type = 'subject'
			AND entity_id IN (SELECT id::text FROM subjects WHERE name = $1)`, name); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM knowledge_edges WHERE from_kp IN
			(SELECT id FROM knowledge_points WHERE subject_id = (SELECT id FROM subjects WHERE name = $1))
			OR to_kp IN (SELECT id FROM knowledge_points WHERE subject_id = (SELECT id FROM subjects WHERE name = $1))`, name); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM knowledge_points WHERE subject_id =
			(SELECT id FROM subjects WHERE name = $1)`, name); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM curricula WHERE subject_id =
			(SELECT id FROM subjects WHERE name = $1)`, name); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM subjects WHERE name = $1`, name); err != nil {
			t.Fatal(err)
		}
	}
	clean()
	t.Cleanup(clean)

	dir := t.TempDir()
	kp := `subject: ` + name + `
curriculum: smoke
points:
  - code: smoke.newsubject.1
    name: 新学科知识点
    level: 1
    sort_order: 10
`
	if err := os.WriteFile(filepath.Join(dir, "kp-newsubject.yaml"), []byte(kp), 0o644); err != nil {
		t.Fatal(err)
	}

	v0 := catalogVersion(t, ctx, pool)
	sum, err := seed.Apply(ctx, pool, loadSmokeDataset(t, dir), false, true)
	if err != nil {
		t.Fatalf("apply: %v", err)
	}
	if !sum.VersionBumped || sum.Version != v0+1 {
		t.Fatalf("版本应推进到 %d, got %+v", v0+1, sum)
	}
	// 1 条 subject + 1 条 curriculum + 1 条 knowledge_point upsert
	if sum.ChangesLogged != 3 {
		t.Fatalf("应记 3 条变更日志（学科 + 课程体系 + 知识点）, got %d", sum.ChangesLogged)
	}
	var n int
	if err := pool.QueryRow(ctx, `SELECT COUNT(*) FROM catalog_changes
		WHERE version = $1 AND entity_type = 'subject' AND op = 'upsert'`, sum.Version).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 1 {
		t.Fatalf("应有 1 条 subject upsert 日志, got %d", n)
	}
}

// TestCatalogLogPruneSmoke 变更日志裁剪：保留最近 K 个版本，更旧的删除。
// 注意：裁剪按全局版本阈值执行，会清掉其他测试遗留的低版本日志行（冒烟库可接受）。
func TestCatalogLogPruneSmoke(t *testing.T) {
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

	// 独占标记：entity_id 为负数（真实实体 id 恒为正），清理时按它识别
	const markerPrefix = "-9"
	cleanMarkers := func() {
		if _, err := pool.Exec(ctx,
			`DELETE FROM catalog_changes WHERE entity_id LIKE $1`, markerPrefix+"%"); err != nil {
			t.Fatal(err)
		}
	}
	cleanMarkers()
	t.Cleanup(cleanMarkers)

	var maxVersion int64
	if err := pool.QueryRow(ctx,
		`SELECT COALESCE(MAX(version), 0) FROM catalog_changes`).Scan(&maxVersion); err != nil {
		t.Fatal(err)
	}
	// 铺 55 个版本的标记行（每版本 1 条），保留最近 50 个版本 → 最旧 5 个版本被裁
	for v := maxVersion + 1; v <= maxVersion+55; v++ {
		if _, err := pool.Exec(ctx,
			`INSERT INTO catalog_changes (version, entity_type, entity_id, op) VALUES ($1, 'knowledge_point', $2, 'upsert')`,
			v, fmt.Sprintf("%s%d", markerPrefix, v)); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := seed.PruneCatalogChanges(ctx, pool, 50); err != nil {
		t.Fatalf("prune: %v", err)
	}
	var remain int
	if err := pool.QueryRow(ctx,
		`SELECT COUNT(*) FROM catalog_changes WHERE entity_id LIKE $1`, markerPrefix+"%").Scan(&remain); err != nil {
		t.Fatal(err)
	}
	if remain != 50 {
		t.Fatalf("裁剪后标记行应剩 50 条, got %d", remain)
	}
	var minVersion int64
	if err := pool.QueryRow(ctx,
		`SELECT MIN(version) FROM catalog_changes WHERE entity_id LIKE $1`, markerPrefix+"%").Scan(&minVersion); err != nil {
		t.Fatal(err)
	}
	if minVersion != maxVersion+6 {
		t.Fatalf("最旧的 5 个标记版本应被裁掉, min version = %d, want %d", minVersion, maxVersion+6)
	}
}
