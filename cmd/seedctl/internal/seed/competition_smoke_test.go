// 冒烟测试：竞赛轨道与标签词表 apply（SMOKE_DATABASE_URL 启用，默认跳过）。
// 命名空间隔离：专用学科 id 32093（subject name compsmoke），开头与结尾均清理；
// 该 id 若被其他学科占用则拒绝清理。
package seed_test

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/cmd/seedctl/internal/seed"
)

// 学科 id 由 identity 序列分配，真实学科会占用 90 之后的小号，故用高位 id。
const compSmokeSubjectID = 32093

func writeCompetitionSmokeSeed(t *testing.T, dir string, withTopic bool) {
	t.Helper()
	files := map[string]string{
		"course/kp-course.yaml": `subject: compsmoke
curriculum: smoke
points:
  - {code: compsmoke.93, name: 课内年级, level: 1}
  - {code: compsmoke.93.1, name: 课内章, level: 2, parent: compsmoke.93}
  - {code: compsmoke.93.1.1, name: 课内知识点, level: 3, parent: compsmoke.93.1, grade_range: [8, 8], summary: 课内。}
`,
		"track/meta.yaml": `track: compsmoke-olympiad
name: 冒烟竞赛轨道
version: 0.1.0-draft
levels:
  - {code: junior-contest, name: 初中竞赛, sort_order: 1, stages: [junior]}
`,
		"track/kp-framework.yaml": `subject: compsmoke
track: compsmoke-olympiad
points:
  - {code: compsmoke.comp.compsmokeolympiad.1, name: 竞赛模块, level: 1}
  - {code: compsmoke.comp.compsmokeolympiad.1.1, name: 竞赛章, level: 2, parent: compsmoke.comp.compsmokeolympiad.1}
  - {code: compsmoke.comp.compsmokeolympiad.1.1.1, name: 竞赛点一, level: 3, parent: compsmoke.comp.compsmokeolympiad.1.1, competition_level: junior-contest, summary: 一。}
  - {code: compsmoke.comp.compsmokeolympiad.1.1.2, name: 竞赛点二, level: 3, parent: compsmoke.comp.compsmokeolympiad.1.1, competition_level: junior-contest, summary: 二。}
`,
		"track/edges.yaml": `edges:
  - {from: compsmoke.93.1.1, to: compsmoke.comp.compsmokeolympiad.1.1.1, type: EXTENDS, weight: 0.8, source: LLM_SUGGESTED}
  - {from: compsmoke.comp.compsmokeolympiad.1.1.1, to: compsmoke.comp.compsmokeolympiad.1.1.2, type: PREREQUISITE, weight: 0.9, source: LLM_SUGGESTED}
`,
	}
	tags := "tags:\n  - {code: contest.compsmoke.cup, facet: contest, subject: compsmoke, track: compsmoke-olympiad, name: 冒烟杯, organizer: 冒烟主办方, stages: [junior]}\n"
	if withTopic {
		tags += "  - {code: topic.compsmoke.number, facet: topic, subject: compsmoke, name: 冒烟专题, stages: [junior]}\n"
	}
	files["tags.yaml"] = tags
	for name, body := range files {
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

func cleanCompetitionSmokeNamespace(t *testing.T, ctx context.Context, pool *pgxpool.Pool) {
	t.Helper()
	var name string
	err := pool.QueryRow(ctx, `SELECT name FROM subjects WHERE id = $1`, compSmokeSubjectID).Scan(&name)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		t.Fatal(err)
	}
	if err == nil && name != "compsmoke" {
		t.Fatalf("subject id %d belongs to %q; refusing to clean it", compSmokeSubjectID, name)
	}
	for _, stmt := range []string{
		`DELETE FROM knowledge_edges
		 WHERE from_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)
		    OR to_kp IN (SELECT id FROM knowledge_points WHERE subject_id = $1)`,
		`DELETE FROM knowledge_points WHERE subject_id = $1`,
		`DELETE FROM competition_tags WHERE subject_id = $1`,
		`DELETE FROM user_competition_tracks WHERE track_id IN (SELECT id FROM competition_tracks WHERE subject_id = $1)`,
		`DELETE FROM competition_tracks WHERE subject_id = $1`,
		`DELETE FROM user_curricula WHERE subject_id = $1`,
		`DELETE FROM curricula WHERE subject_id = $1`,
		`DELETE FROM subjects WHERE id = $1`,
	} {
		if _, err := pool.Exec(ctx, stmt, compSmokeSubjectID); err != nil {
			t.Fatal(err)
		}
	}
}

func countEntityChanges(t *testing.T, ctx context.Context, pool *pgxpool.Pool, version int64, entityType string) int {
	t.Helper()
	var n int
	if err := pool.QueryRow(ctx,
		`SELECT COUNT(*) FROM catalog_changes WHERE version = $1 AND entity_type = $2`,
		version, entityType).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func TestSeedctlCompetitionApplySmoke(t *testing.T) {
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
	var reg *string
	if err := pool.QueryRow(ctx, `SELECT to_regclass('competition_tracks')::text`).Scan(&reg); err != nil {
		t.Fatal(err)
	}
	if reg == nil {
		t.Skip("competition_tracks 不存在（迁移 000049 未应用），跳过")
	}

	cleanCompetitionSmokeNamespace(t, ctx, pool)
	t.Cleanup(func() { cleanCompetitionSmokeNamespace(t, ctx, pool) })
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES ($1, 'compsmoke')`, compSmokeSubjectID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO catalog_meta (id, version) VALUES (1, 1) ON CONFLICT (id) DO NOTHING`); err != nil {
		t.Fatal(err)
	}

	dir := t.TempDir()
	writeCompetitionSmokeSeed(t, dir, true)

	// ---- 1. 首次 apply：轨道、节点、边进 catalog 变更日志；标签不进 ----
	v0 := catalogVersion(t, ctx, pool)
	sum, err := seed.Apply(ctx, pool, loadSmokeDataset(t, dir), false)
	if err != nil {
		t.Fatalf("apply #1: %v", err)
	}
	if sum.TracksAdded != 1 || sum.PointsAdded != 7 || sum.EdgesAdded != 2 || sum.TagsAdded != 2 {
		t.Fatalf("首次 apply 计数错误: %+v", sum)
	}
	if !sum.VersionBumped || sum.Version != v0+1 {
		t.Fatalf("版本应推进到 %d: %+v", v0+1, sum)
	}
	for entity, want := range map[string]int{
		"competition_track": 1, "competition_node": 4, "competition_edge": 2,
		"knowledge_point": 3, "knowledge_edge": 0, "curriculum": 1,
	} {
		if n := countEntityChanges(t, ctx, pool, v0+1, entity); n != want {
			t.Fatalf("%s 变更日志应 %d 条, got %d", entity, want, n)
		}
	}
	var trackNodes, curriculumOnTrack int
	if err := pool.QueryRow(ctx, `
		SELECT COUNT(*) FILTER (WHERE track_id IS NOT NULL),
		       COUNT(*) FILTER (WHERE track_id IS NOT NULL AND curriculum_id IS NOT NULL)
		FROM knowledge_points WHERE subject_id = $1`, compSmokeSubjectID).Scan(&trackNodes, &curriculumOnTrack); err != nil {
		t.Fatal(err)
	}
	if trackNodes != 4 || curriculumOnTrack != 0 {
		t.Fatalf("轨道节点应 4 个且不挂 curriculum: nodes=%d withCurriculum=%d", trackNodes, curriculumOnTrack)
	}
	var origin string
	var trackLinked bool
	if err := pool.QueryRow(ctx, `SELECT origin, track_id IS NOT NULL FROM competition_tags WHERE code = 'contest.compsmoke.cup'`).
		Scan(&origin, &trackLinked); err != nil {
		t.Fatal(err)
	}
	if origin != "seed" || !trackLinked {
		t.Fatalf("seed 标签 origin/track 错误: origin=%s track=%v", origin, trackLinked)
	}

	// ---- 2. 幂等：diff clean，重复 apply 不推进版本 ----
	d, err := seed.Diff(ctx, pool, loadSmokeDataset(t, dir))
	if err != nil {
		t.Fatalf("diff: %v", err)
	}
	if !d.Clean() || d.CleanTracks != 1 || d.CleanTags != 2 {
		t.Fatalf("apply 后应 CLEAN:\n%s", d.Report())
	}
	sum, err = seed.Apply(ctx, pool, loadSmokeDataset(t, dir), false)
	if err != nil {
		t.Fatalf("apply #2: %v", err)
	}
	if sum.VersionBumped || sum.TagsSkipped != 2 {
		t.Fatalf("重复 apply 应全部跳过: %+v", sum)
	}

	// ---- 3. 删除种子标签 + prune：只弃用，不推进 catalog 版本 ----
	writeCompetitionSmokeSeed(t, dir, false)
	v1 := catalogVersion(t, ctx, pool)
	sum, err = seed.Apply(ctx, pool, loadSmokeDataset(t, dir), true)
	if err != nil {
		t.Fatalf("apply prune: %v", err)
	}
	if sum.TagsDeprecated != 1 || sum.VersionBumped || catalogVersion(t, ctx, pool) != v1 {
		t.Fatalf("prune 应只弃用 1 个标签且不推进版本: %+v", sum)
	}
	var deprecated bool
	if err := pool.QueryRow(ctx, `SELECT deprecated FROM competition_tags WHERE code = 'topic.compsmoke.number'`).Scan(&deprecated); err != nil {
		t.Fatal(err)
	}
	if !deprecated {
		t.Fatal("被移除的 seed 标签应弃用而非删除")
	}

	// ---- 4. proposal 来源标签与种子 code 冲突：apply 整体失败 ----
	if _, err := pool.Exec(ctx, `UPDATE competition_tags SET origin = 'proposal' WHERE code = 'contest.compsmoke.cup'`); err != nil {
		t.Fatal(err)
	}
	if _, err := seed.Apply(ctx, pool, loadSmokeDataset(t, dir), false); err == nil || !strings.Contains(err.Error(), "contest.compsmoke.cup") {
		t.Fatalf("proposal 标签冲突应报错: %v", err)
	}
}
