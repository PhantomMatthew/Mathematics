package main

import (
	"context"
	"log"
	"os"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/pkg/syncretention"
	"github.com/phantommatthew/mathematics/services/practice/internal/clients"
	"github.com/phantommatthew/mathematics/services/practice/internal/pipeline"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
	"github.com/phantommatthew/mathematics/services/practice/internal/worker"
)

// practice-svc：变式生成管线 + 练习套卷 + 判分（ARCHITECTURE.md §9）
// 依赖：PostgreSQL、llm-gateway（生成/验证）、mistake-svc（取原题内容）

func main() {
	addr := envOr("PRACTICE_SVC_ADDR", ":9103")
	dsn := envOr("DATABASE_URL", "postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable")
	llmAddr := envOr("LLM_GATEWAY_ADDR", "localhost:9100")
	mistakeAddr := envOr("MISTAKE_SVC_ADDR_INTERNAL", "localhost:9101")

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		log.Fatalf("connect postgres: %v", err)
	}
	defer pool.Close()

	// 鉴权 fail-closed：仅 AUTH_DEV_MODE=true 允许 x-user-id 回退；
	// 否则 JWT_SECRET 必配（≥32 字节且非已知 dev 值），不合规拒绝启动
	devMode := auth.DevModeFromEnv()
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", devMode)
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}
	authInterceptor := auth.UnaryInterceptor(authMgr, devMode, "practice")

	llmClient, err := clients.NewLLMClient(llmAddr, authMgr)
	if err != nil {
		log.Fatalf("llm client: %v", err)
	}
	mistakeLoader, err := clients.NewMistakeLoader(mistakeAddr, authMgr)
	if err != nil {
		log.Fatalf("mistake client: %v", err)
	}
	// 服务端 RPC 用（KP/SMART 组卷、答错转错题），与 pipeline 的 loader 分开以便独立演进
	mistakeClient, err := clients.NewMistakeClient(mistakeAddr, authMgr)
	if err != nil {
		log.Fatalf("mistake client: %v", err)
	}
	// 知识点路径（生成 prompt 上下文）；knowledge-svc 不可达时 pipeline 降级留空
	knowledgeClient, err := clients.NewKnowledgeClient(envOr("KNOWLEDGE_SVC_ADDR_INTERNAL", "localhost:9104"), authMgr)
	if err != nil {
		log.Fatalf("knowledge client: %v", err)
	}
	// SMART 组卷「到期未掌握」数据源
	reviewClient, err := clients.NewReviewClient(envOr("REVIEW_SVC_ADDR_INTERNAL", "localhost:9102"), authMgr)
	if err != nil {
		log.Fatalf("review client: %v", err)
	}

	// 生成 worker + 主观题判分 worker 后台运行
	// 事件触发（generation.requested / grading.requested）为实时路径，30s 轮询兜底；
	// KAFKA_BROKERS 未配置时 NewConsumerFromEnv 返回 Noop（订阅空转），退化为纯轮询
	// PRACTICE_SEMDUP_THRESHOLD：语义去重余弦相似度阈值（§9.3 第④层），缺省 0.92；
	// EMBED 调用失败时 pipeline 内部降级为仅 SimHash，不阻塞生成
	p := pipeline.New(sqlcdb.New(pool), llmClient, mistakeLoader, knowledgeClient).
		WithSubjectProvider(knowledgeClient).
		WithEmbedder(llmClient, envFloat("PRACTICE_SEMDUP_THRESHOLD", 0.92))
	ec := eventbus.NewConsumerFromEnv("practice-svc")
	defer ec.Close()
	w := worker.New(pool, p).WithConsumer(ec)
	g := worker.NewGrader(pool, llmClient).WithSubjectProvider(knowledgeClient).WithConsumer(ec)
	workerCtx, stopWorker := context.WithCancel(context.Background())
	defer stopWorker()
	go w.Run(workerCtx)
	go g.Run(workerCtx)
	// 同步历史清理：practice_data 无 tombstone，仅清理 push 幂等记录，不推进 sync_retention 边界
	if syncretention.EnabledFromEnv() {
		syncretention.Start(workerCtx, pool, syncretention.Config{
			Scope: "practice_data", Sequence: "practice_sync_seq", LockKey: 7311003,
			Retention: syncretention.RetentionFromEnv(),
		}, syncretention.IntervalFromEnv())
	}

	grpcx.ServeWithOptions(addr, func(gs *grpc.Server) {
		practicev1.RegisterPracticeOpsServiceServer(gs, server.NewOpsServer(pool))
		practicev1.RegisterPracticeServiceServer(gs, server.NewPracticeServer(pool, mistakeClient,
			server.WithSubjectProvider(knowledgeClient),
			server.WithContentSnapshotter(knowledgeClient),
			server.WithDailyGenerateLimit(int32(envInt("PRACTICE_DAILY_GENERATE_LIMIT", 3))),
			server.WithReviewDueProvider(reviewClient)))
	}, []grpc.UnaryServerInterceptor{
		authInterceptor,
		auth.RequireInternalMethods(devMode, append(server.OpsMethods,
			"/practice.v1.PracticeService/DescribeBankPaper",
			"/practice.v1.PracticeService/ReviewAttempt")...),
	},
		grpcx.WithServiceName("practice"), grpcx.WithNacos())
}

func envInt(key string, def int) int {
	if v := os.Getenv(key); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return def
}

func envFloat(key string, def float64) float64 {
	if v := os.Getenv(key); v != "" {
		if f, err := strconv.ParseFloat(v, 64); err == nil && f > 0 {
			return f
		}
	}
	return def
}

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}
