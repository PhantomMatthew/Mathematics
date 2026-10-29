package server_test

// 冒烟测试：真实 Postgres 上的导出闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：建任务 → 手工跑一轮 worker tick → DONE + PDF 落盘；失败路径置 FAILED。
// mistake-svc 用内存 fake（实现 worker.MistakeLister），验证真实链路需起 mistake-svc。

import (
	"context"
	"errors"
	"os"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/export/internal/server"
	"github.com/phantommatthew/mathematics/services/export/internal/worker"
)

type fakeLister struct {
	items []*mistakev1.Mistake
	err   error
}

func (f *fakeLister) ListMistakes(_ context.Context, _ uuid.UUID, _ int32, _ int32) ([]*mistakev1.Mistake, error) {
	return f.items, f.err
}

func TestExportLoopSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "3"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	cleanExportSmokeState(t, pool)

	srv := server.NewExportServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	outDir := t.TempDir()

	fake := &fakeLister{items: []*mistakev1.Mistake{
		{
			Id: uuid.New().String(), SubjectId: 1, Mastery: commonv1.MasteryStatus_UNMASTERED,
			Content: &commonv1.ProblemContent{
				StemText:  "计算 <b>1+1</b> 的值", // 含 HTML 特殊字符，验证转义
				StemLatex: "1+1=2",
				Answer:    "2",
				Analysis:  "直接相加",
			},
			CreatedAt: timestamppb.Now(),
		},
		{Id: uuid.New().String(), SubjectId: 1, Content: &commonv1.ProblemContent{StemText: "第二题", Answer: "略"}, CreatedAt: timestamppb.Now()},
		{Id: uuid.New().String(), SubjectId: 1, Content: &commonv1.ProblemContent{StemText: "第三题", Answer: "略"}, CreatedAt: timestamppb.Now()},
		{Id: uuid.New().String(), SubjectId: 1, Content: &commonv1.ProblemContent{StemText: "第四题", Answer: "略"}, CreatedAt: timestamppb.Now()},
	}}
	w := worker.New(pool, fake, outDir, smokeFontPath(t))

	// 1. 建任务：WORKBOOK → PENDING
	resp, err := srv.CreateExport(sctx, &exportv1.CreateExportRequest{
		Type:    exportv1.ExportType_WORKBOOK,
		Filters: &exportv1.ExportFilters{SubjectId: 1},
	})
	if err != nil {
		t.Fatalf("CreateExport: %v", err)
	}
	if resp.Status != exportv1.ExportStatus_PENDING {
		t.Fatalf("初始状态应为 PENDING, got %v", resp.Status)
	}
	// 非法类型被拒
	if _, err := srv.CreateExport(sctx, &exportv1.CreateExportRequest{}); err == nil {
		t.Fatal("UNSPECIFIED 类型应被拒")
	}

	// 2. 手工跑一轮 worker tick → DONE + PDF 落盘
	w.TickOnce(ctx)
	job, err := srv.GetExport(sctx, &exportv1.GetExportRequest{Id: resp.ExportId})
	if err != nil {
		t.Fatalf("GetExport: %v", err)
	}
	if job.Status != exportv1.ExportStatus_DONE {
		t.Fatalf("tick 后应为 DONE, got %v (error=%s)", job.Status, job.Error)
	}
	if job.PageCount != 2 { // 4 题 / 3 题一页 = 2 页
		t.Fatalf("page_count = %d, want 2", job.PageCount)
	}
	if !strings.HasSuffix(job.DownloadUrl, ".pdf") {
		t.Fatalf("download_url 应指向 PDF 产物: %s", job.DownloadUrl)
	}
	raw, err := os.ReadFile(job.DownloadUrl)
	if err != nil {
		t.Fatalf("PDF 未落盘: %v", err)
	}
	if len(raw) == 0 || !strings.HasPrefix(string(raw), "%PDF") {
		t.Fatal("PDF 产物为空或缺 %PDF 魔数")
	}
	// 中文不乱码的前提：TrueType 字体子集已内嵌
	if !strings.Contains(string(raw), "FontFile2") {
		t.Fatal("PDF 未内嵌字体子集（FontFile2），中文将乱码")
	}

	// 3. RETEST_PAPER：同样产出 PDF
	resp2, err := srv.CreateExport(sctx, &exportv1.CreateExportRequest{Type: exportv1.ExportType_RETEST_PAPER})
	if err != nil {
		t.Fatalf("CreateExport RETEST_PAPER: %v", err)
	}
	w.TickOnce(ctx)
	job2, err := srv.GetExport(sctx, &exportv1.GetExportRequest{Id: resp2.ExportId})
	if err != nil {
		t.Fatalf("GetExport RETEST_PAPER: %v", err)
	}
	raw, err = os.ReadFile(job2.DownloadUrl)
	if err != nil {
		t.Fatalf("RETEST_PAPER PDF 未落盘: %v", err)
	}
	if len(raw) == 0 || !strings.HasPrefix(string(raw), "%PDF") {
		t.Fatal("RETEST_PAPER PDF 产物为空或缺 %PDF 魔数")
	}

	// 4. 失败路径：lister 报错 → FAILED + error
	fake.err = errors.New("mistake-svc down")
	resp3, err := srv.CreateExport(sctx, &exportv1.CreateExportRequest{Type: exportv1.ExportType_WORKBOOK})
	if err != nil {
		t.Fatalf("CreateExport: %v", err)
	}
	w.TickOnce(ctx)
	failed, err := srv.GetExport(sctx, &exportv1.GetExportRequest{Id: resp3.ExportId})
	if err != nil {
		t.Fatalf("GetExport failed job: %v", err)
	}
	if failed.Status != exportv1.ExportStatus_FAILED || !strings.Contains(failed.Error, "mistake-svc down") {
		t.Fatalf("应为 FAILED 且带 error: %+v", failed)
	}
	fake.err = nil

	// 5. ListExports：3 条任务，倒序
	list, err := srv.ListExports(sctx, &exportv1.ListExportsRequest{Page: &commonv1.PageRequest{Limit: 10}})
	if err != nil {
		t.Fatalf("ListExports: %v", err)
	}
	if len(list.Items) != 3 {
		t.Fatalf("应有 3 条导出任务, got %d", len(list.Items))
	}
	if list.Items[0].Id != resp3.ExportId {
		t.Fatal("列表应按 created_at 倒序")
	}
	// 分页：limit=2 → has_more + cursor 续页
	page1, err := srv.ListExports(sctx, &exportv1.ListExportsRequest{Page: &commonv1.PageRequest{Limit: 2}})
	if err != nil {
		t.Fatalf("ListExports page1: %v", err)
	}
	if len(page1.Items) != 2 || !page1.Page.HasMore {
		t.Fatalf("第一页应有 2 条且 has_more: %+v", page1.Page)
	}
	page2, err := srv.ListExports(sctx, &exportv1.ListExportsRequest{Page: &commonv1.PageRequest{Limit: 2, Cursor: page1.Page.NextCursor}})
	if err != nil {
		t.Fatalf("ListExports page2: %v", err)
	}
	if len(page2.Items) != 1 || page2.Page.HasMore {
		t.Fatalf("第二页应有 1 条且无更多: %+v", page2.Page)
	}

	// 6. 他人不可见
	other := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uuid.New()})
	if _, err := srv.GetExport(other, &exportv1.GetExportRequest{Id: resp.ExportId}); err == nil {
		t.Fatal("其他用户不应读到该导出任务")
	}
}
