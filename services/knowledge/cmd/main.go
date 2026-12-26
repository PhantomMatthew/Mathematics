package main

import (
	"context"
	"log"
	"os"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/clients"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/server"
)

// knowledge-svc：知识树 / 脉络 / 诊断 / catalog 同步（ARCHITECTURE.md §10）
// 依赖：PostgreSQL、mistake-svc（个人染色数据）

func main() {
	profiles := subjectprofile.Default()
	if path := os.Getenv("SUBJECT_PROFILES_FILE"); path != "" {
		var err error
		profiles, err = subjectprofile.Load(path)
		if err != nil {
			log.Fatalf("subject profiles config: %v", err)
		}
	}
	addr := os.Getenv("KNOWLEDGE_SVC_ADDR")
	if addr == "" {
		addr = ":9104"
	}
	dsn := os.Getenv("DATABASE_URL")
	if dsn == "" {
		dsn = "postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable"
	}
	mistakeAddr := os.Getenv("MISTAKE_SVC_ADDR_INTERNAL")
	if mistakeAddr == "" {
		mistakeAddr = "localhost:9101"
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
	authInterceptor := auth.UnaryInterceptor(authMgr, devMode, "knowledge")
	// 调用方服务名在处理函数内二次校验（MirrorCompetitionTags → mistake-svc，GetContentSnapshot → practice-svc）
	internalOnly := auth.RequireInternalMethods(devMode, internalOnlyMethods...)

	stats, err := clients.NewStatsClient(mistakeAddr, authMgr)
	if err != nil {
		log.Fatalf("mistake stats client: %v", err)
	}

	grpcx.ServeWithOptions(addr, func(gs *grpc.Server) {
		knowledgev1.RegisterKnowledgeServiceServer(gs, server.NewKnowledgeServer(pool, stats, server.WithSubjectProfiles(profiles)))
	}, []grpc.UnaryServerInterceptor{authInterceptor, internalOnly},
		grpcx.WithServiceName("knowledge"), grpcx.WithNacos())
}

var internalOnlyMethods = []string{
	knowledgev1.KnowledgeService_MirrorCompetitionTags_FullMethodName,
	knowledgev1.KnowledgeService_GetContentSnapshot_FullMethodName,
	knowledgev1.KnowledgeService_GetMnemonicContext_FullMethodName,
}
