// Package worker 导出任务消费循环：认领任务 → 拉取错题 → 渲染 PDF
// （typst→gofpdf→HTML 降级链，见 renderArtifact）→ 落盘 → 更新状态。
package worker

import (
	"bytes"
	"context"
	"errors"
	"log"
	"math/rand"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/encoding/protojson"

	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/export/internal/render"
	"github.com/phantommatthew/mathematics/services/export/internal/repo/sqlcdb"
)

const (
	// maxExportItems caps matching output, not the candidates scanned for filters.
	maxExportItems = 500
	// pollInterval 兜底轮询间隔（事件触发为主，见 cmd/main.go 订阅 export.requested）
	pollInterval = 30 * time.Second
)

// MistakeLister 抽象 mistake-svc 拉取接口（生产为 clients.MistakeClient，测试可内存 fake）。
type MistakeLister interface {
	ListMistakes(ctx context.Context, userID uuid.UUID, subjectID int32, limit int32) ([]*mistakev1.Mistake, error)
}

type Worker struct {
	pool      *pgxpool.Pool
	lister    MistakeLister
	outputDir string
	fontPath  string      // 为空则降级 HTML 产物
	s3        *storage.S3 // 非 nil = S3 模式：产物入桶，download_url 存 s3:// 标记
	interval  time.Duration
}

// Option Worker 可选依赖。
type Option func(*Worker)

// WithS3 uploads artifacts to S3 instead of local disk.
func WithS3(s3 *storage.S3) Option {
	return func(w *Worker) { w.s3 = s3 }
}

// New fontPath 为 CJK 字体路径（PDF 渲染用）；传空串表示字体不可用，产物降级为打印友好 HTML。
func New(pool *pgxpool.Pool, lister MistakeLister, outputDir, fontPath string, opts ...Option) *Worker {
	w := &Worker{pool: pool, lister: lister, outputDir: outputDir, fontPath: fontPath, interval: pollInterval}
	for _, opt := range opts {
		opt(w)
	}
	return w
}

// Run 阻塞运行消费循环。事件链路：export.requested → 立即 TickOnce（cmd/main.go 订阅）；
// 本循环为兜底（事件丢失、Kafka 未配置、宿主机重启期间的积压任务均靠轮询收敛）。
func (w *Worker) Run(ctx context.Context) {
	ticker := time.NewTicker(w.interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			w.TickOnce(ctx)
		}
	}
}

// TickOnce 认领并处理一个 PENDING 任务；无任务时立即返回。导出供测试手工驱动，
// 也是 export.requested 事件的处理入口（重复触发无害：SKIP LOCKED 认领 + 无任务即返回）。
func (w *Worker) TickOnce(ctx context.Context) {
	q := sqlcdb.New(w.pool)
	if err := q.RecoverExportJobs(ctx); err != nil {
		log.Printf("recover export jobs: %v", err)
		return
	}
	job, err := q.ClaimExportJob(ctx)
	if errors.Is(err, pgx.ErrNoRows) {
		return
	}
	if err != nil {
		log.Printf("claim export job: %v", err)
		return
	}
	ctx, cancel := context.WithTimeout(ctx, 9*time.Minute)
	defer cancel()
	if err := w.process(ctx, q, job); err != nil {
		log.Printf("export job %s failed: %v", job.ID, err)
		if mErr := q.MarkExportJobFailed(ctx, sqlcdb.MarkExportJobFailedParams{
			ID:         job.ID,
			Error:      pgtype.Text{String: err.Error(), Valid: true},
			ClaimToken: job.ClaimToken,
		}); mErr != nil {
			log.Printf("mark export job %s failed: %v", job.ID, mErr)
		}
	}
}

// process 单个任务全流程：解析 filters/options → 拉错题（本地二次过滤）→ 渲染 → 落盘 → DONE。
func (w *Worker) process(ctx context.Context, q *sqlcdb.Queries, job sqlcdb.ExportJob) error {
	var filters exportv1.ExportFilters
	if len(job.Filters) > 0 {
		if err := protojson.Unmarshal(job.Filters, &filters); err != nil {
			return err
		}
	}
	var options exportv1.ExportOptions
	if len(job.Options) > 0 {
		if err := protojson.Unmarshal(job.Options, &options); err != nil {
			return err
		}
	}
	jobType := exportv1.ExportType_WORKBOOK
	if job.Type == "RETEST_PAPER" {
		jobType = exportv1.ExportType_RETEST_PAPER
	}

	mistakes, err := w.filteredMistakes(ctx, job.UserID, &filters)
	if err != nil {
		return err
	}
	if options.Shuffle {
		rand.Shuffle(len(mistakes), func(i, j int) { mistakes[i], mistakes[j] = mistakes[j], mistakes[i] })
	}
	mistakes = applyQuestionLimit(mistakes, options.GetQuestionLimit())

	// 产物：PDF 优先（内嵌 CJK 字体子集）；字体缺失或渲染失败降级打印友好 HTML，不阻断导出
	content, ext := w.renderArtifact(jobType, mistakes)
	downloadURL, err := w.storeArtifact(ctx, job.ID, uuid.UUID(job.ClaimToken.Bytes), content, ext)
	if err != nil {
		return err
	}

	pageCount := int32(0)
	if len(mistakes) > 0 {
		pageCount = int32((len(mistakes) + render.ProblemsPerPage - 1) / render.ProblemsPerPage)
	}
	// download_url：local 模式为本地路径（dev 占位）；s3 模式为 s3://{bucket}/{key} 标记，
	// GetExport 时换 1h 预签名 URL（proto 注释约定 1 小时有效）。
	return q.MarkExportJobDone(ctx, sqlcdb.MarkExportJobDoneParams{
		ID:          job.ID,
		DownloadUrl: pgtype.Text{String: downloadURL, Valid: true},
		PageCount:   pgtype.Int4{Int32: pageCount, Valid: true},
		ClaimToken:  job.ClaimToken,
	})
}

func applyQuestionLimit(mistakes []*mistakev1.Mistake, limit int32) []*mistakev1.Mistake {
	if limit > 0 && len(mistakes) > int(limit) {
		return mistakes[:limit]
	}
	return mistakes
}

func (w *Worker) filteredMistakes(ctx context.Context, uid uuid.UUID, filters *exportv1.ExportFilters) ([]*mistakev1.Mistake, error) {
	mistakes, err := w.lister.ListMistakes(ctx, uid, filters.SubjectId, 0)
	if err != nil {
		return nil, err
	}
	mistakes = applyFilters(mistakes, filters)
	if len(mistakes) > maxExportItems {
		mistakes = mistakes[:maxExportItems]
	}
	return mistakes, nil
}

// storeArtifact 产物落存储并返回 download_url 标记：
// s3 模式返回 s3://{bucket}/{key}；claim suffix prevents stale retries overwriting artifacts.
// local 模式落 outputDir 本地盘（现状，dev 占位）。
func (w *Worker) storeArtifact(ctx context.Context, jobID, claimToken uuid.UUID, content []byte, ext string) (string, error) {
	name := jobID.String() + "-" + claimToken.String()
	if w.s3 != nil {
		key := "exports/" + name + ext
		contentType := "application/pdf"
		if ext == ".html" {
			contentType = "text/html; charset=utf-8"
		}
		if err := w.s3.Put(ctx, key, bytes.NewReader(content), int64(len(content)), contentType); err != nil {
			return "", err
		}
		return "s3://" + w.s3.Bucket() + "/" + key, nil
	}
	if err := os.MkdirAll(w.outputDir, 0o755); err != nil {
		return "", err
	}
	path := filepath.Join(w.outputDir, name+ext)
	if err := os.WriteFile(path, content, 0o644); err != nil {
		return "", err
	}
	return path, nil
}

// renderArtifact 选产物格式：EXPORT_RENDERER=typst|gofpdf（缺省 typst）；
// 降级链 typst（二进制缺失/编译失败）→ gofpdf（字体缺失跳过）→ 打印友好 HTML，不阻断导出。
func (w *Worker) renderArtifact(jobType exportv1.ExportType, mistakes []*mistakev1.Mistake) ([]byte, string) {
	if w.fontPath == "" {
		return []byte(render.HTML(jobType, mistakes)), ".html"
	}
	renderer := strings.ToLower(strings.TrimSpace(os.Getenv("EXPORT_RENDERER")))
	if renderer == "" || renderer == "typst" {
		pdf, err := render.TypstPDF(jobType, mistakes, w.fontPath)
		if err == nil {
			return pdf, ".pdf"
		}
		log.Printf("render typst pdf failed (fallback gofpdf): %v", err)
	}
	pdf, err := render.PDF(jobType, mistakes, w.fontPath)
	if err == nil {
		return pdf, ".pdf"
	}
	log.Printf("render gofpdf pdf failed (fallback html): %v", err)
	return []byte(render.HTML(jobType, mistakes)), ".html"
}

// applyFilters 本地过滤 kp_ids / mastery / 日期区间（subject 已下推 mistake-svc）。
func applyFilters(mistakes []*mistakev1.Mistake, f *exportv1.ExportFilters) []*mistakev1.Mistake {
	kpSet := make(map[int64]bool, len(f.KpIds))
	for _, id := range f.KpIds {
		kpSet[id] = true
	}
	masterySet := make(map[string]bool, len(f.Mastery))
	for _, m := range f.Mastery {
		masterySet[m] = true
	}
	var from, to time.Time
	if f.DateFrom != "" {
		from, _ = time.Parse("2006-01-02", f.DateFrom)
	}
	if f.DateTo != "" {
		// date_to 含当日：取次日零点作右开边界
		if t, err := time.Parse("2006-01-02", f.DateTo); err == nil {
			to = t.Add(24 * time.Hour)
		}
	}

	out := mistakes[:0]
	for _, m := range mistakes {
		if len(kpSet) > 0 && !hasAnyKp(m.KpIds, kpSet) {
			continue
		}
		if len(masterySet) > 0 && !masterySet[m.Mastery.String()] {
			continue
		}
		created := m.GetCreatedAt().AsTime()
		if !from.IsZero() && created.Before(from) {
			continue
		}
		if !to.IsZero() && !created.Before(to) {
			continue
		}
		out = append(out, m)
	}
	return out
}

func hasAnyKp(ids []int64, set map[int64]bool) bool {
	for _, id := range ids {
		if set[id] {
			return true
		}
	}
	return false
}
