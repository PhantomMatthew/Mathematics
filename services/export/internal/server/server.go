// Package server 实现 ExportService gRPC 接口：导出任务的创建与查询。
// 渲染由 internal/worker 异步完成（export_jobs 队列表 + SKIP LOCKED），
// 创建任务同事务经 outbox 发 export.requested 事件触发 worker 立即认领。
package server

import (
	"context"
	"errors"
	"log"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/export/internal/events"
	"github.com/phantommatthew/mathematics/services/export/internal/repo/sqlcdb"
)

const (
	defaultPageLimit = 20
	maxPageLimit     = 100
)

type ExportServer struct {
	exportv1.UnimplementedExportServiceServer
	pool *pgxpool.Pool
	pub  outbox.Publisher
	s3   *storage.S3 // 非 nil = S3 模式：GetExport 把 s3:// 标记换成预签名 URL
}

// Option ExportServer 可选依赖。
type Option func(*ExportServer)

// WithS3 注入对象存储（download_url 的 s3:// 标记 → 预签名 URL 换发）。
func WithS3(s3 *storage.S3) Option {
	return func(s *ExportServer) { s.s3 = s3 }
}

func NewExportServer(pool *pgxpool.Pool, opts ...Option) *ExportServer {
	s := &ExportServer{pool: pool, pub: *outbox.NewPublisher()}
	for _, opt := range opts {
		opt(s)
	}
	return s
}

// CreateExport 校验后落库 export_jobs（status=PENDING），同事务 outbox 落 export.requested
// 事件（§5.3 模式：写库成功 ⇒ 事件必达），由 worker 订阅触发异步渲染；轮询兜底。
func (s *ExportServer) CreateExport(ctx context.Context, req *exportv1.CreateExportRequest) (*exportv1.CreateExportResponse, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	if req.Type != exportv1.ExportType_WORKBOOK && req.Type != exportv1.ExportType_RETEST_PAPER {
		return nil, status.Error(codes.InvalidArgument, "type must be WORKBOOK or RETEST_PAPER")
	}
	if options := req.GetOptions(); options != nil && options.QuestionLimit != nil {
		if limit := options.GetQuestionLimit(); limit < 1 || limit > 500 {
			return nil, status.Error(codes.InvalidArgument, "question_limit must be between 1 and 500")
		}
	}
	// date_from/date_to 服务端校验（YYYY-MM-DD）：非法格式在此 400，
	// 不放行给 worker（worker 内 time.Parse 吞错会静默退化为不过滤）
	if f := req.GetFilters(); f != nil {
		if f.DateFrom != "" {
			if _, err := time.Parse("2006-01-02", f.DateFrom); err != nil {
				return nil, status.Error(codes.InvalidArgument, "INVALID_DATE_FROM: 需为 YYYY-MM-DD")
			}
		}
		if f.DateTo != "" {
			if _, err := time.Parse("2006-01-02", f.DateTo); err != nil {
				return nil, status.Error(codes.InvalidArgument, "INVALID_DATE_TO: 需为 YYYY-MM-DD")
			}
		}
	}

	filters, err := protojson.Marshal(req.GetFilters())
	if err != nil {
		return nil, status.Errorf(codes.InvalidArgument, "filters: %v", err)
	}
	options, err := protojson.Marshal(req.GetOptions())
	if err != nil {
		return nil, status.Errorf(codes.InvalidArgument, "options: %v", err)
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)

	id := uuid.New()
	row, err := sqlcdb.New(tx).CreateExportJob(ctx, sqlcdb.CreateExportJobParams{
		ID: id, UserID: uid, Type: req.Type.String(),
		Filters: filters, Options: options,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "create export job: %v", err)
	}
	// key 用 user_id（Kafka Hash 分区保同用户事件有序，§5.2）
	ev, err := eventbus.NewEvent(events.TopicExportRequested, events.RequestedPayload{
		ExportID: id.String(),
		UserID:   uid.String(),
		Type:     req.Type.String(),
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "build event: %v", err)
	}
	if err := s.pub.PublishTx(ctx, tx, events.TopicExportRequested, uid.String(), ev); err != nil {
		return nil, status.Errorf(codes.Internal, "publish event: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return &exportv1.CreateExportResponse{
		ExportId: row.ID.String(),
		Status:   statusToProto(row.Status),
	}, nil
}

func (s *ExportServer) GetExport(ctx context.Context, req *exportv1.GetExportRequest) (*exportv1.ExportJob, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	id, err := uuid.Parse(req.Id)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid id")
	}
	row, err := sqlcdb.New(s.pool).GetExportJob(ctx, sqlcdb.GetExportJobParams{ID: id, UserID: uid})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "export job not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "get export job: %v", err)
	}
	job := jobToProto(row)
	// s3:// 标记 → 1h 预签名 URL（proto 注释约定 1 小时有效）；presign 失败降级原样返回
	if s.s3 != nil {
		job.DownloadUrl = s.resolveDownloadURL(ctx, job.DownloadUrl)
	}
	return job, nil
}

// resolveDownloadURL download_url 为 s3://{bucket}/{key} 标记时换成预签名 GET URL；
// 非标记（local 路径）或桶不匹配原样返回，presign 失败降级原样并记日志。
func (s *ExportServer) resolveDownloadURL(ctx context.Context, downloadURL string) string {
	key, ok := strings.CutPrefix(downloadURL, "s3://"+s.s3.Bucket()+"/")
	if !ok {
		return downloadURL
	}
	u, err := s.s3.PresignGet(ctx, key, time.Hour)
	if err != nil {
		log.Printf("presign download url %q: %v", downloadURL, err)
		return downloadURL
	}
	return u
}

// ListExports OFFSET 分页：cursor 即偏移量字符串。
func (s *ExportServer) ListExports(ctx context.Context, req *exportv1.ListExportsRequest) (*exportv1.ListExportsResponse, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	limit := req.GetPage().GetLimit()
	if limit <= 0 || limit > maxPageLimit {
		limit = defaultPageLimit
	}
	var offset int64
	if c := req.GetPage().GetCursor(); c != "" {
		offset, err = strconv.ParseInt(c, 10, 32)
		if err != nil || offset < 0 {
			return nil, status.Error(codes.InvalidArgument, "invalid cursor")
		}
	}

	rows, err := sqlcdb.New(s.pool).ListExportJobs(ctx, sqlcdb.ListExportJobsParams{
		UserID: uid, Limit: limit + 1, Offset: int32(offset),
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list export jobs: %v", err)
	}

	resp := &exportv1.ListExportsResponse{Page: &commonv1.PageResponse{}}
	if len(rows) > int(limit) {
		rows = rows[:limit]
		resp.Page.HasMore = true
		resp.Page.NextCursor = strconv.FormatInt(offset+int64(limit), 10)
	}
	for _, row := range rows {
		resp.Items = append(resp.Items, jobToProto(row))
	}
	return resp, nil
}

var statusToProtoMap = map[string]exportv1.ExportStatus{
	"PENDING":   exportv1.ExportStatus_PENDING,
	"RENDERING": exportv1.ExportStatus_RENDERING,
	"DONE":      exportv1.ExportStatus_DONE,
	"FAILED":    exportv1.ExportStatus_FAILED,
}

func statusToProto(s string) exportv1.ExportStatus {
	if v, ok := statusToProtoMap[s]; ok {
		return v
	}
	return exportv1.ExportStatus_EXPORT_STATUS_UNSPECIFIED
}

func jobToProto(row sqlcdb.ExportJob) *exportv1.ExportJob {
	job := &exportv1.ExportJob{
		Id:        row.ID.String(),
		Status:    statusToProto(row.Status),
		CreatedAt: timestamppb.New(row.CreatedAt),
	}
	switch row.Type {
	case "WORKBOOK":
		job.Type = exportv1.ExportType_WORKBOOK
	case "RETEST_PAPER":
		job.Type = exportv1.ExportType_RETEST_PAPER
	}
	if row.DownloadUrl.Valid {
		job.DownloadUrl = row.DownloadUrl.String
	}
	if row.PageCount.Valid {
		job.PageCount = row.PageCount.Int32
	}
	if row.Error.Valid {
		job.Error = row.Error.String
	}
	return job
}
