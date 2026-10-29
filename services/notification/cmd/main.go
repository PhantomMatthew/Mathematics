package main

import (
	"context"
	"log"
	"os"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"

	notificationv1 "github.com/phantommatthew/mathematics/gen/notification/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/delayqueue"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/services/notification/internal/consumer"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
	"github.com/redis/go-redis/v9"
)

// notification-svc：推送令牌管理 + APNs/FCM 推送（ARCHITECTURE.md §5.1）
// 事件消费：mistake.recognized / generation.completed → 推送（§5.2/§5.4）；
// 复习提醒：后台 worker 轮询 Redis 延迟队列（REDIS_ADDR 未配置则不启动）；
// SendPush RPC 为补偿通道。Provider 默认 Mock，可由 PUSH_PROVIDER=http 启用真实 APNs/FCM。

func main() {
	addr := os.Getenv("NOTIFICATION_SVC_ADDR")
	if addr == "" {
		addr = ":9108"
	}
	dsn := os.Getenv("DATABASE_URL")
	if dsn == "" {
		dsn = "postgres://postgres:postgres@localhost:5432/mistakes_notification?sslmode=disable"
	}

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
	authInterceptor := auth.UnaryInterceptor(authMgr, devMode, "notification")

	// 默认 Mock；PUSH_PROVIDER=http 时加载真实 APNs/FCM 配置，错误配置拒绝启动。
	provider, err := server.NewProviderFromEnv()
	if err != nil {
		log.Fatalf("push provider config: %v", err)
	}
	log.Printf("push provider=%s", provider.Name())
	eventConsumer := eventbus.NewConsumerFromEnv(consumer.Name)
	defer eventConsumer.Close()
	nc := consumer.New(pool, provider)
	coolingDays, err := consumer.CoolingDaysFromEnv()
	if err != nil {
		log.Fatalf("cooling days config: %v", err)
	}
	lifecycle := consumer.NewLifecycle(pool, coolingDays)
	subCtx, stop := context.WithCancel(context.Background())
	defer stop()
	for _, sub := range []struct {
		topic   string
		handler eventbus.Handler
	}{
		{eventbus.TopicMistakeRecognized, nc.HandleMistakeRecognized},
		{eventbus.TopicGenerationCompleted, nc.HandleGenerationCompleted},
		{eventbus.TopicAssignmentAssigned, nc.HandleAssignmentAssigned},
		{eventbus.TopicAssignmentDueSoon, nc.HandleAssignmentDueSoon},
		{eventbus.TopicAssignmentDueSummary, nc.HandleAssignmentDueSummary},
		{eventbus.TopicUserDeleted, lifecycle.HandleUserDeleted},
		{eventbus.TopicUserRestored, lifecycle.HandleUserRestored},
		{eventbus.TopicAssignmentNudge, nc.HandleAssignmentNudge},
	} {
		go func() {
			if err := eventConsumer.Subscribe(subCtx, sub.topic, sub.handler); err != nil && subCtx.Err() == nil {
				log.Printf("subscribe %s 退出: %v", sub.topic, err)
			}
		}()
	}

	// 免打扰延后推送 worker（PG 持久化，不依赖 Redis）；轮询间隔 NOTIFICATION_DEFERRED_POLL_INTERVAL（默认 30s）。
	deferredInterval := 30 * time.Second
	if v := os.Getenv("NOTIFICATION_DEFERRED_POLL_INTERVAL"); v != "" {
		d, err := time.ParseDuration(v)
		if err != nil || d <= 0 {
			log.Fatalf("NOTIFICATION_DEFERRED_POLL_INTERVAL=%q 非法（需正的 Go duration，如 30s）", v)
		}
		deferredInterval = d
	}
	go consumer.NewDeferredWorker(pool, provider, deferredInterval).Run(subCtx)
	go lifecycle.RunSweeper(subCtx, 10*time.Minute)

	// 复习提醒延迟队列 worker：每 2s 轮询 PopDue，到期推送（REDIS_ADDR 未配置则不启动）。
	if redisAddr := os.Getenv("REDIS_ADDR"); redisAddr != "" {
		rdb := redis.NewClient(&redis.Options{Addr: redisAddr})
		defer rdb.Close()
		reminderWorker := consumer.NewReminderWorker(pool, provider,
			delayqueue.New(rdb, delayqueue.ReviewReminderPrefix))
		go reminderWorker.Run(subCtx)
		log.Printf("复习提醒 worker 已启动 redis=%s", redisAddr)
	}

	grpcx.ServeWithOptions(addr, func(gs *grpc.Server) {
		notificationv1.RegisterNotificationServiceServer(gs,
			server.NewNotificationServer(pool, provider))
	}, []grpc.UnaryServerInterceptor{
		authInterceptor,
		// SendPush 是服务间补偿通道：仅 internal 令牌可调（防终端用户 token
		// 伪造 target user 推送骚扰/欺骗内容）；注册/注销令牌仍走用户身份
		auth.RequireInternalMethods(devMode, "/notification.v1.NotificationService/SendPush"),
	},
		grpcx.WithServiceName("notification"), grpcx.WithNacos())
}
