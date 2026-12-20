package worker

// renderArtifact 渲染器选择与降级链测试：EXPORT_RENDERER=typst|gofpdf（缺省 typst）；
// typst 二进制缺失回退 gofpdf；字体缺失回退 HTML。

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/export/internal/fontdl"
	"github.com/phantommatthew/mathematics/services/export/internal/repo/sqlcdb"
)

type filterLister struct {
	items []*mistakev1.Mistake
}

func (l filterLister) ListMistakes(_ context.Context, _ uuid.UUID, _ int32, limit int32) ([]*mistakev1.Mistake, error) {
	if limit > 0 && int(limit) < len(l.items) {
		return l.items[:limit], nil
	}
	return l.items, nil
}

func TestFilterBeforeExportLimit(t *testing.T) {
	items := make([]*mistakev1.Mistake, maxExportItems+1)
	for i := range items {
		items[i] = &mistakev1.Mistake{Id: uuid.New().String(), KpIds: []int64{1}}
	}

	items[maxExportItems].KpIds = []int64{2}
	w := New(nil, filterLister{items: items}, "", "")
	filtered, err := w.filteredMistakes(context.Background(), uuid.New(), &exportv1.ExportFilters{KpIds: []int64{2}})
	if err != nil {
		t.Fatal(err)
	}
	if len(filtered) != 1 || filtered[0].Id != items[maxExportItems].Id {
		t.Fatal("matching item beyond the first 500 candidates was omitted")
	}
	filtered, err = w.filteredMistakes(context.Background(), uuid.New(), &exportv1.ExportFilters{})
	if err != nil || len(filtered) != maxExportItems {
		t.Fatalf("matched-output cap not preserved: count=%d, err=%v", len(filtered), err)
	}
}

func TestApplyQuestionLimit(t *testing.T) {
	items := make([]*mistakev1.Mistake, 5)
	for i := range items {
		items[i] = &mistakev1.Mistake{Id: uuid.New().String()}
	}
	limited := applyQuestionLimit(items, 2)
	if len(limited) != 2 || limited[0].Id != items[0].Id || limited[1].Id != items[1].Id {
		t.Fatalf("question limit should preserve the first two ordered items: %+v", limited)
	}
	if got := applyQuestionLimit(items, 0); len(got) != len(items) {
		t.Fatalf("zero limit should preserve all items: %d", len(got))
	}
	if got := applyQuestionLimit(items, 10); len(got) != len(items) {
		t.Fatalf("limit above candidate count should preserve all items: %d", len(got))
	}
}

func TestExportClaimRecoveryAndFencingSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	uid, id := uuid.New(), uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users(id) VALUES ($1)`, uid); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO export_jobs(id,user_id,type,created_at) VALUES ($1,$2,'WORKBOOK','1900-01-01')`, id, uid); err != nil {
		t.Fatal(err)
	}
	q := sqlcdb.New(pool)
	old, err := q.ClaimExportJob(ctx)
	if err != nil || old.ID != id {
		t.Fatalf("claim: id=%s err=%v", old.ID, err)
	}
	if err := q.RecoverExportJobs(ctx); err != nil {
		t.Fatal(err)
	}
	fresh, err := q.GetExportJob(ctx, sqlcdb.GetExportJobParams{ID: id, UserID: uid})
	if err != nil || fresh.Status != "RENDERING" || fresh.ClaimToken != old.ClaimToken {
		t.Fatalf("unexpired lease was recovered: %+v, %v", fresh, err)
	}
	if _, err := pool.Exec(ctx, `UPDATE export_jobs SET claimed_at=now()-interval '11 minutes' WHERE id=$1`, id); err != nil {
		t.Fatal(err)
	}
	if err := q.RecoverExportJobs(ctx); err != nil {
		t.Fatal(err)
	}
	current, err := q.ClaimExportJob(ctx)
	if err != nil || current.ID != id || current.ClaimToken == old.ClaimToken {
		t.Fatalf("expired claim not reassigned: %+v, %v", current, err)
	}
	if err := q.MarkExportJobDone(ctx, sqlcdb.MarkExportJobDoneParams{
		ID: id, DownloadUrl: pgtype.Text{String: "stale", Valid: true}, ClaimToken: old.ClaimToken,
	}); err != nil {
		t.Fatal(err)
	}
	if err := q.MarkExportJobFailed(ctx, sqlcdb.MarkExportJobFailedParams{ID: id, ClaimToken: old.ClaimToken}); err != nil {
		t.Fatal(err)
	}
	fresh, err = q.GetExportJob(ctx, sqlcdb.GetExportJobParams{ID: id, UserID: uid})
	if err != nil || fresh.Status != "RENDERING" || fresh.DownloadUrl.Valid {
		t.Fatalf("stale worker overwrote current claim: %+v, %v", fresh, err)
	}
	if err := q.MarkExportJobDone(ctx, sqlcdb.MarkExportJobDoneParams{
		ID: id, DownloadUrl: pgtype.Text{String: "current", Valid: true}, ClaimToken: current.ClaimToken,
	}); err != nil {
		t.Fatal(err)
	}
	fresh, err = q.GetExportJob(ctx, sqlcdb.GetExportJobParams{ID: id, UserID: uid})
	if err != nil || fresh.Status != "DONE" || fresh.DownloadUrl.String != "current" {
		t.Fatalf("current worker could not complete: %+v, %v", fresh, err)
	}
}

func renderTestFont(t *testing.T) string {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	root := filepath.Join(filepath.Dir(file), "..", "..", "..", "..")
	p := filepath.Join(root, fontdl.DefaultPath)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	if err := fontdl.Ensure(ctx, p); err != nil {
		t.Skipf("字体不可用（无网络？）: %v", err)
	}
	return p
}

func renderTestMistakes() []*mistakev1.Mistake {
	return []*mistakev1.Mistake{{Content: &commonv1.ProblemContent{
		StemText:  `计算 $\frac{1}{2}$ 的值`,
		StemLatex: `x^{2} + 1 = 0`,
		Answer:    "1",
	}}}
}

// 缺省（EXPORT_RENDERER 未设）走 typst：真实 typst 出 PDF。
func TestRenderArtifactTypstDefault(t *testing.T) {
	if b := os.Getenv("TYPST_BIN"); b != "" {
		if _, err := os.Stat(b); err != nil {
			t.Skipf("TYPST_BIN=%s 不可用: %v", b, err)
		}
	} else if _, err := exec.LookPath("typst"); err != nil {
		t.Skip("typst 二进制不在 PATH")
	}
	font := renderTestFont(t)
	w := New(nil, nil, "", font)
	content, ext := w.renderArtifact(exportv1.ExportType_WORKBOOK, renderTestMistakes())
	if ext != ".pdf" || !bytes.HasPrefix(content, []byte("%PDF")) {
		t.Fatalf("缺省渲染器应出 PDF, ext=%s", ext)
	}
}

// typst 二进制缺失：记日志回退 gofpdf，仍出 PDF。
func TestRenderArtifactTypstMissingBinFallback(t *testing.T) {
	t.Setenv("TYPST_BIN", "/nonexistent/typst-bin")
	font := renderTestFont(t)
	w := New(nil, nil, "", font)
	content, ext := w.renderArtifact(exportv1.ExportType_WORKBOOK, renderTestMistakes())
	if ext != ".pdf" || !bytes.HasPrefix(content, []byte("%PDF")) {
		t.Fatalf("typst 缺失应回退 gofpdf 出 PDF, ext=%s", ext)
	}
}

// EXPORT_RENDERER=gofpdf 直选 gofpdf（typst 缺失也不受影响）。
func TestRenderArtifactGofpdf(t *testing.T) {
	t.Setenv("EXPORT_RENDERER", "gofpdf")
	t.Setenv("TYPST_BIN", "/nonexistent/typst-bin")
	font := renderTestFont(t)
	w := New(nil, nil, "", font)
	content, ext := w.renderArtifact(exportv1.ExportType_WORKBOOK, renderTestMistakes())
	if ext != ".pdf" || !bytes.HasPrefix(content, []byte("%PDF")) {
		t.Fatalf("gofpdf 应出 PDF, ext=%s", ext)
	}
}

// 字体缺失：降级 HTML。
func TestRenderArtifactNoFont(t *testing.T) {
	t.Setenv("EXPORT_RENDERER", "typst")
	w := New(nil, nil, "", "")
	content, ext := w.renderArtifact(exportv1.ExportType_WORKBOOK, renderTestMistakes())
	if ext != ".html" || !bytes.Contains(content, []byte("<html")) {
		t.Fatalf("字体缺失应降级 HTML, ext=%s", ext)
	}
}
