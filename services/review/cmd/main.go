package main

import (
	"context"
	"log"
	"os"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"

	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/delayqueue"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/pkg/syncretention"
	"github.com/phantommatthew/mathematics/services/review/internal/server"
	"github.com/redis/go-redis/v9"
)

// review-svc：复习计划 / 间隔重复 / 判分回灌（ARCHITECTURE.md §8）
// 事件：消费 mistake.confirmed（建计划）与 practice.graded（回灌）；
// 生产 review.completed（SubmitReviewLog 同事务 outbox → stats-svc）。
// Kafka 未配置（KAFKA_BROKERS 为空）时消费者为 Noop，RPC 补偿通道仍可用。
// 复习提醒：计划创建/改期后 Push 进 Redis 延迟队列（REDIS_ADDR 未配置则 Noop），
// 由 notification-svc 到期消费推送。

// internalOnlyMethods 纯内部方法（proto 标注的 MQ 补偿通道，无网关/用户直连路径）：
// 仅接受 internal 服务令牌，终端用户 access token 直连拒绝
// （防伪造建计划/判分回灌污染自己的 SRS 状态）。GetTodayQueue 等用户方法不在此列。
var internalOnlyMethods = []string{
	"/review.v1.ReviewService/CreatePlan",
	"/review.v1.ReviewService/ApplyPracticeResult",
}

func main() {
	addr := os.Getenv("REVIEW_SVC_ADDR")
	if addr == "" {
		addr = ":9102"
	}
	dsn := os.Getenv("DATABASE_URL")
	if dsn == "" {
		dsn = "postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable"
	}

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		log.Fatalf("connect postgres: %v", err)
	}
	defer pool.Close()

	// 复习提醒延迟队列（REDIS_ADDR 未配置时 Noop：服务照常启动，仅不入队提醒）。
	// 与 notification-svc 共用前缀 delayqueue.ReviewReminderPrefix。
	var reminderPusher server.ReminderPusher
	if redisAddr := os.Getenv("REDIS_ADDR"); redisAddr != "" {
		rdb := redis.NewClient(&redis.Options{Addr: redisAddr})
		defer rdb.Close()
		reminderPusher = server.NewRedisReminderPusher(delayqueue.New(rdb, delayqueue.ReviewReminderPrefix))
		log.Printf("复习提醒延迟队列已启用 redis=%s", redisAddr)
	}

	// 事件消费（KAFKA_BROKERS 未配置时 Noop，仅记日志）
	consumer := eventbus.NewConsumerFromEnv("review-svc")
	defer consumer.Close()
	handler := server.NewEventHandler(pool, server.WithEventReminderPusher(reminderPusher))
	subCtx, subCancel := context.WithCancel(context.Background())
	defer subCancel()
	go func() {
		if err := consumer.Subscribe(subCtx, eventbus.TopicMistakeConfirmed, handler.HandleMistakeConfirmed); err != nil {
			log.Printf("subscribe %s: %v", eventbus.TopicMistakeConfirmed, err)
		}
	}()
	go func() {
		if err := consumer.Subscribe(subCtx, eventbus.TopicPracticeGraded, handler.HandlePracticeGraded); err != nil {
			log.Printf("subscribe %s: %v", eventbus.TopicPracticeGraded, err)
		}
	}()

	// 同步历史清理：review_data 无 tombstone，仅清理 push 幂等记录，不推进 sync_retention 边界
	if syncretention.EnabledFromEnv() {
		syncretention.Start(subCtx, pool, syncretention.Config{
			Scope: "review_data", Sequence: "review_sync_seq", LockKey: 7311002,
			Retention: syncretention.RetentionFromEnv(),
		}, syncretention.IntervalFromEnv())
	}

	// 漏复习补偿（REVIEW_CATCHUP_ENABLED=false 关闭）
	if os.Getenv("REVIEW_CATCHUP_ENABLED") != "false" {
		interval, err := time.ParseDuration(os.Getenv("REVIEW_CATCHUP_INTERVAL"))
		if err != nil || interval <= 0 {
			interval = time.Hour
		}
		server.StartCatchUp(subCtx, pool, server.CatchUpConfig{
			Grace:      time.Duration(envInt("REVIEW_CATCHUP_GRACE_DAYS", 3)) * 24 * time.Hour,
			DailyCap:   envInt("REVIEW_CATCHUP_DAILY_CAP", 10),
			WindowDays: envInt("REVIEW_CATCHUP_WINDOW_DAYS", 7),
		}, interval, reminderPusher)
	}

	// 鉴权 fail-closed：仅 AUTH_DEV_MODE=true 允许 x-user-id 回退；
	// 否则 JWT_SECRET 必配（≥32 字节且非已知 dev 值），不合规拒绝启动
	devMode := auth.DevModeFromEnv()
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", devMode)
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}
	authInterceptor := auth.UnaryInterceptor(authMgr, devMode, "review")

	grpcx.ServeWithOptions(addr, func(gs *grpc.Server) {
		reviewv1.RegisterReviewServiceServer(gs,
			server.NewReviewServer(pool,
				server.WithNewQuota(int32(envInt("REVIEW_NEW_QUOTA_PER_DAY", 20))),
				server.WithReminderPusher(reminderPusher)))
	}, []grpc.UnaryServerInterceptor{
		authInterceptor,
		auth.RequireInternalMethods(devMode, internalOnlyMethods...),
	},
		grpcx.WithServiceName("review"), grpcx.WithNacos())
}

func envInt(key string, def int) int {
	if v := os.Getenv(key); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return def
}
