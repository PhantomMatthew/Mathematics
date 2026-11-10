package main

import (
	"context"
	"log"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/pkg/syncretention"
	"github.com/phantommatthew/mathematics/services/mistake/internal/knowledgeclient"
	"github.com/phantommatthew/mathematics/services/mistake/internal/retention"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

// mistake-svc：错题 CRUD / 同步（scope=user_data）
// 事件生产：mistake.created / mistake.confirmed 经同事务 outbox（relay 投递）；
// 事件消费：mistake.recognized → 回写识别结果（KAFKA_BROKERS 未配置时 Noop，仅日志）。

// internalOnlyMethods 纯内部方法（proto 标注，调用链核实：ApplyOcrResult←ocr-svc、
// GetKpStats←knowledge-svc、CreateMistake←practice-svc，网关均不代理给用户）：
// 仅接受 internal 服务令牌，终端用户 access token 直连拒绝
// （防伪造 OCR 回写/判分数据污染、越权创建错题）。ListMistakes 等同时面向
// 用户与 export-svc 的方法不在此列（越权面由 internal 令牌 aud 约束覆盖）。
var internalOnlyMethods = []string{
	"/mistake.v1.MistakeService/ApplyOcrResult",
	"/mistake.v1.MistakeService/GetKpStats",
	"/mistake.v1.MistakeService/CreateMistake",
}

func main() {
	addr := os.Getenv("MISTAKE_SVC_ADDR")
	if addr == "" {
		addr = ":9101"
	}
	dsn := os.Getenv("DATABASE_URL")
	if dsn == "" {
		dsn = "postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable"
	}

	connCtx, connCancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer connCancel()
	pool, err := pgxpool.New(connCtx, dsn)
	if err != nil {
		log.Fatalf("connect postgres: %v", err)
	}
	defer pool.Close()

	// 消费 mistake.recognized（ocr-svc 回写识别结果）；ctx 取消时优雅退出
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	reportsDone := server.StartLearningReports(ctx, pool)
	var syncDone <-chan struct{}
	var knowledgeClient *knowledgeclient.Client
	defer func() {
		stop()
		<-reportsDone
		if syncDone != nil {
			<-syncDone
		}
		if knowledgeClient != nil {
			_ = knowledgeClient.Close()
		}
	}()
	consumer := eventbus.NewConsumerFromEnv("mistake-svc")
	handler := server.NewRecognizedConsumer(pool)
	go func() {
		if err := consumer.Subscribe(ctx, eventbus.TopicMistakeRecognized, handler.Handle); err != nil && ctx.Err() == nil {
			log.Printf("consume %s: %v", eventbus.TopicMistakeRecognized, err)
		}
	}()

	// 同步历史清理（SYNC_RETENTION_DAYS 默认 90；SYNC_CLEANUP_ENABLED=false 关闭）
	if syncretention.EnabledFromEnv() {
		syncretention.Start(ctx, pool, syncretention.Config{
			Scope: "user_data", Sequence: "mistake_sync_seq", LockKey: 7311001,
			Retention: syncretention.RetentionFromEnv(), Purge: retention.PurgeTombstones,
		}, syncretention.IntervalFromEnv())
	}

	// 鉴权 fail-closed：仅 AUTH_DEV_MODE=true 允许 x-user-id 回退；
	// 否则 JWT_SECRET 必配（≥32 字节且非已知 dev 值），不合规拒绝启动
	devMode := auth.DevModeFromEnv()
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", devMode)
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}
	authInterceptor := auth.UnaryInterceptor(authMgr, devMode, "mistake")
	llmAddress := os.Getenv("LLM_GATEWAY_ADDR")
	if llmAddress == "" {
		llmAddress = "localhost:9100"
	}
	llmClient, llmConnection, err := server.NewLearningModelClient(llmAddress, authMgr)
	if err != nil {
		log.Fatalf("learning model client: %v", err)
	}
	defer llmConnection.Close()

	svc := server.NewMistakeServer(pool).WithLearningAI(llmClient)
	if competitionTagSyncEnabled() {
		knowledgeAddr := strings.TrimSpace(os.Getenv("KNOWLEDGE_SVC_ADDR_INTERNAL"))
		if knowledgeAddr == "" {
			log.Printf("competition tag sync skipped: KNOWLEDGE_SVC_ADDR_INTERNAL is empty")
		} else {
			client, err := knowledgeclient.New(knowledgeAddr, authMgr)
			if err != nil {
				log.Fatalf("competition tag mirror: %v", err)
			}
			knowledgeClient = client
			svc = svc.WithCompetitionTags(client)
			done := make(chan struct{})
			syncDone = done
			go func() {
				defer close(done)
				svc.RunCompetitionTagSync(ctx, competitionTagSyncInterval())
			}()
		}
	}

	grpcx.ServeWithOptions(addr, func(gs *grpc.Server) {
		mistakev1.RegisterMistakeServiceServer(gs, svc)
	}, []grpc.UnaryServerInterceptor{
		authInterceptor,
		auth.RequireInternalMethods(devMode, internalOnlyMethods...),
	},
		grpcx.WithServiceName("mistake"), grpcx.WithNacos())
	// grpcx 信号驱动优雅退出后返回；defer stop() 取消消费者 ctx
}

func competitionTagSyncEnabled() bool {
	switch strings.ToLower(strings.TrimSpace(os.Getenv("COMPETITION_TAG_SYNC_ENABLED"))) {
	case "0", "false", "no", "off":
		return false
	default:
		return true
	}
}

func competitionTagSyncInterval() time.Duration {
	raw := strings.TrimSpace(os.Getenv("COMPETITION_TAG_SYNC_INTERVAL"))
	if raw == "" {
		return 10 * time.Minute
	}
	interval, err := time.ParseDuration(raw)
	if err != nil || interval <= 0 {
		log.Printf("invalid COMPETITION_TAG_SYNC_INTERVAL %q, using 10m", raw)
		return 10 * time.Minute
	}
	return interval
}
