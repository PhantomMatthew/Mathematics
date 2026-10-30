package main

import (
	"context"
	"net"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func TestLearningMaintenanceStopsWithServiceContext(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	select {
	case <-server.StartLearningReports(ctx, nil):
	case <-time.After(time.Second):
		t.Fatal("learning maintenance worker leaked after service shutdown")
	}
}

// 内部方法闸门冒烟：按 main 的真实拦截器链（UnaryInterceptor + RequireInternalMethods）
// 验证——用户 access token 调内部方法拒绝；aud 正确的 internal 令牌放行（到达 handler，
// Unimplemented 证明已过闸）；aud 指向其他服务的 internal 令牌拒绝；用户方法不受闸影响。
func TestInternalMethodGate(t *testing.T) {
	mgr := auth.NewManager("test-secret-32-bytes-padded-xxxx", "mistake-app")
	lis := bufconn.Listen(1024 * 1024)
	gs := grpc.NewServer(grpc.ChainUnaryInterceptor(
		auth.UnaryInterceptor(mgr, false, "mistake"),
		auth.RequireInternalMethods(false, internalOnlyMethods...),
	))
	mistakev1.RegisterMistakeServiceServer(gs, mistakev1.UnimplementedMistakeServiceServer{})
	go func() { _ = gs.Serve(lis) }()
	t.Cleanup(gs.Stop)
	conn, err := grpc.NewClient("passthrough:///bufnet",
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) {
			return lis.DialContext(ctx)
		}),
		grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		t.Fatalf("dial bufconn: %v", err)
	}
	t.Cleanup(func() { conn.Close() })
	cli := mistakev1.NewMistakeServiceClient(conn)

	withToken := func(tok string) context.Context {
		return metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", "Bearer "+tok))
	}
	access, _, _, err := mgr.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	internalOK, _ := mgr.IssueInternal("ocr-svc", "mistake", uuid.New())
	internalWrongAud, _ := mgr.IssueInternal("ocr-svc", "review", uuid.New())

	ocrReq := &mistakev1.ApplyOcrResultRequest{MistakeId: uuid.NewString()}

	// 用户 access token 调内部方法 → 拒绝（闸门 PermissionDenied）
	if _, err := cli.ApplyOcrResult(withToken(access), ocrReq); status.Code(err) != codes.PermissionDenied {
		t.Errorf("access token 调 ApplyOcrResult 应 PermissionDenied, got %v", err)
	}
	// aud 正确的 internal 令牌 → 过闸到达 handler（Unimplemented 证明放行）
	if _, err := cli.ApplyOcrResult(withToken(internalOK), ocrReq); status.Code(err) != codes.Unimplemented {
		t.Errorf("internal 令牌调 ApplyOcrResult 应放行, got %v", err)
	}
	// aud 指向其他服务的 internal 令牌 → Unauthenticated（aud 约束）
	if _, err := cli.ApplyOcrResult(withToken(internalWrongAud), ocrReq); status.Code(err) != codes.Unauthenticated {
		t.Errorf("aud=review 令牌调 mistake 应 Unauthenticated, got %v", err)
	}
	// 其余两个内部方法同样拒绝 access token
	if _, err := cli.GetKpStats(withToken(access), &mistakev1.GetKpStatsRequest{}); status.Code(err) != codes.PermissionDenied {
		t.Errorf("access token 调 GetKpStats 应 PermissionDenied, got %v", err)
	}
	if _, err := cli.CreateMistake(withToken(access), &mistakev1.CreateMistakeRequest{}); status.Code(err) != codes.PermissionDenied {
		t.Errorf("access token 调 CreateMistake 应 PermissionDenied, got %v", err)
	}
	// 用户方法 ListMistakes 不受闸影响：access token 直达 handler（Unimplemented）
	if _, err := cli.ListMistakes(withToken(access), &mistakev1.ListMistakesRequest{}); status.Code(err) != codes.Unimplemented {
		t.Errorf("ListMistakes 不应被闸, got %v", err)
	}
}
