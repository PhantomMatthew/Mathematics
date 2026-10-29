package main

import (
	"context"
	"net"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"

	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
)

// 内部方法闸门冒烟：按 main 的真实拦截器链（UnaryInterceptor + RequireInternalMethods）
// 验证——用户 access token 调内部补偿通道拒绝；aud 正确的 internal 令牌放行（到达 handler，
// Unimplemented 证明已过闸）；aud 指向其他服务的 internal 令牌拒绝；用户方法不受闸影响。
func TestInternalMethodGate(t *testing.T) {
	mgr := auth.NewManager("test-secret-32-bytes-padded-xxxx", "mistake-app")
	lis := bufconn.Listen(1024 * 1024)
	gs := grpc.NewServer(grpc.ChainUnaryInterceptor(
		auth.UnaryInterceptor(mgr, false, "review"),
		auth.RequireInternalMethods(false, internalOnlyMethods...),
	))
	reviewv1.RegisterReviewServiceServer(gs, reviewv1.UnimplementedReviewServiceServer{})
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
	cli := reviewv1.NewReviewServiceClient(conn)

	withToken := func(tok string) context.Context {
		return metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", "Bearer "+tok))
	}
	access, _, _, err := mgr.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	internalOK, _ := mgr.IssueInternal("practice-svc", "review", uuid.New())
	internalWrongAud, _ := mgr.IssueInternal("practice-svc", "mistake", uuid.New())

	planReq := &reviewv1.CreatePlanRequest{MistakeId: uuid.NewString()}

	// 用户 access token 调内部方法 → 拒绝（闸门 PermissionDenied）
	if _, err := cli.CreatePlan(withToken(access), planReq); status.Code(err) != codes.PermissionDenied {
		t.Errorf("access token 调 CreatePlan 应 PermissionDenied, got %v", err)
	}
	if _, err := cli.ApplyPracticeResult(withToken(access), &reviewv1.ApplyPracticeResultRequest{}); status.Code(err) != codes.PermissionDenied {
		t.Errorf("access token 调 ApplyPracticeResult 应 PermissionDenied, got %v", err)
	}
	// aud 正确的 internal 令牌 → 过闸到达 handler（Unimplemented 证明放行）
	if _, err := cli.CreatePlan(withToken(internalOK), planReq); status.Code(err) != codes.Unimplemented {
		t.Errorf("internal 令牌调 CreatePlan 应放行, got %v", err)
	}
	// aud 指向其他服务的 internal 令牌 → Unauthenticated（aud 约束）
	if _, err := cli.CreatePlan(withToken(internalWrongAud), planReq); status.Code(err) != codes.Unauthenticated {
		t.Errorf("aud=mistake 令牌调 review 应 Unauthenticated, got %v", err)
	}
	// 用户方法 GetTodayQueue 不受闸影响：access token 直达 handler（Unimplemented）
	if _, err := cli.GetTodayQueue(withToken(access), &reviewv1.GetTodayQueueRequest{}); status.Code(err) != codes.Unimplemented {
		t.Errorf("GetTodayQueue 不应被闸, got %v", err)
	}
}
