package main

import (
	"context"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/redis/go-redis/v9"
	"google.golang.org/grpc"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/delayqueue"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/services/org/internal/clients"
	"github.com/phantommatthew/mathematics/services/org/internal/server"
)

// org-svc：班级/教师端（V4 toB）。组织 / 班级 / 成员角色 / 邀请码 / 班级聚合统计 / 作业。
// 授权为成员关系 RBAC（角色在 DB），不是共享实例多租户隔离（ARCHITECTURE.md §12）。
// 事件：消费 user.deleted 清理成员关系；周期 sweeper 兜底（无 Kafka 时）。

func main() {
	addr := envOr("ORG_SVC_ADDR", ":9109")
	dsn := envOr("DATABASE_URL", "postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable")

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		log.Fatalf("connect postgres: %v", err)
	}
	defer pool.Close()

	devMode := auth.DevModeFromEnv()
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", devMode)
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}

	practice, err := clients.NewPracticeClient(envOr("PRACTICE_SVC_ADDR", "127.0.0.1:9103"), authMgr)
	if err != nil {
		log.Fatalf("practice client: %v", err)
	}
	mistakes, err := clients.NewMistakeClient(envOr("MISTAKE_SVC_ADDR", "127.0.0.1:9101"), authMgr)
	if err != nil {
		log.Fatalf("mistake client: %v", err)
	}
	opts := server.OptionsFromEnv()
	if redisAddr := os.Getenv("REDIS_ADDR"); redisAddr != "" {
		rdb := redis.NewClient(&redis.Options{Addr: redisAddr})
		defer rdb.Close()
		opts = append(opts, server.WithReminderQueue(delayqueue.New(rdb, delayqueue.AssignmentReminderPrefix)))
		log.Printf("assignment reminder queue enabled redis=%s", redisAddr)
	}
	srv := server.NewOrgServer(pool, practice, mistakes, opts...)

	runCtx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	go srv.RunSweeper(runCtx, 10*time.Minute)
	go srv.RunReminderWorker(runCtx) // 未配置 Redis 时立即返回，仅靠 sweeper 的 DB 扫描
	if os.Getenv("KAFKA_BROKERS") != "" {
		ec := eventbus.NewConsumerFromEnv(server.ConsumerName)
		defer ec.Close()
		for topic, h := range map[string]eventbus.Handler{
			eventbus.TopicUserDeleted:  srv.HandleUserDeleted,
			eventbus.TopicUserRestored: srv.HandleUserRestored,
		} {
			go func() {
				if err := ec.Subscribe(runCtx, topic, h); err != nil && runCtx.Err() == nil {
					log.Printf("consume %s: %v", topic, err)
				}
			}()
		}
		log.Printf("kafka consumer started (group=%s topics=%s,%s)", server.ConsumerName, eventbus.TopicUserDeleted, eventbus.TopicUserRestored)
	}

	grpcx.ServeWithOptions(addr, func(gs *grpc.Server) {
		orgv1.RegisterOrgServiceServer(gs, srv)
	}, []grpc.UnaryServerInterceptor{
		auth.UnaryInterceptor(authMgr, devMode, "org"),
		auth.RequireInternalMethods(devMode, "/org.v1.OrgService/PurgeUserMemberships"),
	}, grpcx.WithServiceName("org"), grpcx.WithNacos())
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
