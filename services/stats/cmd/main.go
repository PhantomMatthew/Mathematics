package main

import (
	"context"
	"log"
	"os"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"

	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/services/stats/internal/server"
)

// stats-svc：统计报表 + mv_kp_weakness 物化视图刷新调度（ARCHITECTURE.md §5.1/§8.3）
// mastered 精确口径：mistakes.mastery_changed_at（review-svc 在掌握度变化时维护，迁移 000010）

func main() {
	addr := os.Getenv("STATS_SVC_ADDR")
	if addr == "" {
		addr = ":9106"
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

	// 物化视图刷新调度（STATS_REFRESH_INTERVAL，Go duration 格式，默认 15m）
	interval := 15 * time.Minute
	if v := os.Getenv("STATS_REFRESH_INTERVAL"); v != "" {
		if d, err := time.ParseDuration(v); err == nil && d > 0 {
			interval = d
		} else {
			log.Printf("invalid STATS_REFRESH_INTERVAL %q, fallback to %v", v, interval)
		}
	}
	go server.RunRefresher(context.Background(), pool, interval)

	// 鉴权 fail-closed：仅 AUTH_DEV_MODE=true 允许 x-user-id 回退；
	// 否则 JWT_SECRET 必配（≥32 字节且非已知 dev 值），不合规拒绝启动
	devMode := auth.DevModeFromEnv()
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", devMode)
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}
	authInterceptor := auth.UnaryInterceptor(authMgr, devMode, "stats")

	grpcx.ServeWithOptions(addr, func(gs *grpc.Server) {
		statsv1.RegisterStatsServiceServer(gs, server.NewStatsServer(pool))
	}, []grpc.UnaryServerInterceptor{authInterceptor},
		grpcx.WithServiceName("stats"), grpcx.WithNacos())
}
