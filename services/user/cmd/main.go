package main

import (
	"context"
	"log"
	"os"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/user/internal/server"
	"github.com/phantommatthew/mathematics/services/user/internal/sms"
)

// user-svc：注册登录、用户资料、JWT 签发/刷新（ARCHITECTURE.md §5.1）
// 短信下发：SMS_WEBHOOK_URL 配置时走 webhook；AUTH_DEV_MODE=true 时用 LogSender
// 打掩码日志；两者皆无则启动 fail-fast（见 internal/sms）。
// 用户注销：DeleteAccount RPC 已实现（软删除 + 吊销全部 refresh token）；
// 定期物理清除留给运营任务（§11.1）。

func main() {
	addr := os.Getenv("USER_SVC_ADDR")
	if addr == "" {
		addr = ":9105"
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

	// 鉴权 fail-closed：仅 AUTH_DEV_MODE=true 允许 x-user-id 回退；
	// 否则 JWT_SECRET 必配（≥32 字节且非已知 dev 值），不合规拒绝启动
	devMode := auth.DevModeFromEnv()
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", devMode)
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}
	authInterceptor := auth.UnaryInterceptor(authMgr, devMode, "user")

	smsSender, err := sms.FromEnv()
	if err != nil {
		log.Fatalf("sms sender: %v", err)
	}
	// OBJECT_STORAGE=s3 时头像走对象存储（Stat/预签名/删除）；否则本地盘 dev 模式
	s3, err := storage.FromEnv()
	if err != nil {
		log.Fatalf("object storage: %v", err)
	}
	userSrv := server.NewUserServer(pool, authMgr, smsSender)
	if s3 != nil {
		userSrv.WithAvatarStore(s3, "")
	}
	retentionCtx, stopRetention := context.WithCancel(context.Background())
	defer stopRetention()
	go userSrv.RunAccountGovernanceRetention(retentionCtx)

	grpcx.ServeWithOptions(addr, func(gs *grpc.Server) {
		userv1.RegisterUserServiceServer(gs, userSrv)
	}, []grpc.UnaryServerInterceptor{authInterceptor},
		grpcx.WithServiceName("user"), grpcx.WithNacos())
}
