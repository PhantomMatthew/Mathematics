package main

import (
	"context"
	"log"
	"os"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"

	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/export/internal/clients"
	"github.com/phantommatthew/mathematics/services/export/internal/events"
	"github.com/phantommatthew/mathematics/services/export/internal/fontdl"
	"github.com/phantommatthew/mathematics/services/export/internal/server"
	"github.com/phantommatthew/mathematics/services/export/internal/worker"
)

// export-svc：错题本/再测试卷导出（ARCHITECTURE.md §5.1，表 export_jobs）
// 依赖：PostgreSQL（任务队列）、mistake-svc（组卷数据）。
// 产物：PDF（EXPORT_RENDERER=typst|gofpdf，缺省 typst 公式真排版；降级链 typst→gofpdf→HTML）。
// 触发：CreateExport 经 outbox 发 export.requested，worker 订阅即认领；30s 轮询兜底。
// 对象存储（OBJECT_STORAGE）：local（缺省）产物落 EXPORT_OUTPUT_DIR 本地路径；
// s3 产物入桶 exports/{job_id}{ext}，download_url 存 s3:// 标记，GetExport 换 1h 预签名 URL。

func main() {
	addr := envOr("EXPORT_SVC_ADDR", ":9107")
	dsn := envOr("DATABASE_URL", "postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable")
	mistakeAddr := envOr("MISTAKE_SVC_ADDR_INTERNAL", "localhost:9101")
	outputDir := envOr("EXPORT_OUTPUT_DIR", "./export-output")

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		log.Fatalf("connect postgres: %v", err)
	}
	defer pool.Close()

	// 中文字体就绪：本地存在跳过，缺失按 CDN 源下载；失败降级 HTML 产物（不阻断导出）
	fontPath := envOr("EXPORT_FONT_PATH", fontdl.DefaultPath)
	fontCtx, fontCancel := context.WithTimeout(context.Background(), 3*time.Minute)
	if err := fontdl.Ensure(fontCtx, fontPath); err != nil {
		log.Printf("字体不可用（%v），导出产物降级为 HTML", err)
		fontPath = ""
	}
	fontCancel()
	if fontPath != "" {
		log.Printf("pdf font: %s", fontPath)
	}

	// 鉴权 fail-closed：仅 AUTH_DEV_MODE=true 允许 x-user-id 回退；
	// 否则 JWT_SECRET 必配（≥32 字节且非已知 dev 值），不合规拒绝启动
	devMode := auth.DevModeFromEnv()
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", devMode)
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}
	authInterceptor := auth.UnaryInterceptor(authMgr, devMode, "export")

	mistakeClient, err := clients.NewMistakeClient(mistakeAddr, authMgr)
	if err != nil {
		log.Fatalf("mistake client: %v", err)
	}

	// OBJECT_STORAGE=s3：S3 兼容存储。连不上/建桶失败直接 fatal——配了 s3 却静默降级
	// local 会改变数据落点语义（产物入桶 vs 落盘），属于运维配置错误应尽早暴露。
	s3, err := storage.FromEnv()
	if err != nil {
		log.Fatalf("object storage config: %v", err)
	}
	if s3 != nil {
		s3Ctx, s3Cancel := context.WithTimeout(context.Background(), 10*time.Second)
		err := s3.EnsureBucket(s3Ctx)
		s3Cancel()
		if err != nil {
			log.Fatalf("ensure s3 bucket: %v", err)
		}
		log.Printf("object storage: s3 endpoint=%s bucket=%s", s3.PublicEndpoint(), s3.Bucket())
	}

	// 导出 worker 后台运行（30s 兜底轮询，SKIP LOCKED 认领）
	w := worker.New(pool, mistakeClient, outputDir, fontPath, worker.WithS3(s3))
	workerCtx, stopWorker := context.WithCancel(context.Background())
	defer stopWorker()
	go w.Run(workerCtx)

	// KAFKA_BROKERS 配置时启动事件消费：export.requested → 立即认领一轮（§5.2）。
	// 重复触发无害：SKIP LOCKED 认领 + 无任务即返回；未配置时纯兜底轮询也能收敛。
	if os.Getenv("KAFKA_BROKERS") != "" {
		ec := eventbus.NewConsumerFromEnv(events.ConsumerGroup)
		defer ec.Close()
		go func() {
			err := ec.Subscribe(workerCtx, events.TopicExportRequested, func(ctx context.Context, _ eventbus.Event) error {
				w.TickOnce(ctx)
				return nil
			})
			if err != nil && workerCtx.Err() == nil {
				log.Printf("consume %s: %v", events.TopicExportRequested, err)
			}
		}()
		log.Printf("kafka consumer started (group=%s topic=%s)", events.ConsumerGroup, events.TopicExportRequested)
	}

	grpcx.ServeWithOptions(addr, func(gs *grpc.Server) {
		exportv1.RegisterExportServiceServer(gs, server.NewExportServer(pool, server.WithS3(s3)))
	}, []grpc.UnaryServerInterceptor{authInterceptor},
		grpcx.WithServiceName("export"), grpcx.WithNacos())
}

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}
