package server_test

// 单元测试：ops 面闸门与入参校验（不依赖 PG；校验先于 DB 访问）。
// 闸门按 cmd 的真实拦截器链组装：用户 access token 拒绝，aud 正确的 internal 令牌放行。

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

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

func TestOpsGateAndValidation(t *testing.T) {
	mgr := auth.NewManager("test-secret-32-bytes-padded-xxxx", "mistake-app")
	lis := bufconn.Listen(1024 * 1024)
	gs := grpc.NewServer(grpc.ChainUnaryInterceptor(
		auth.UnaryInterceptor(mgr, false, "practice"),
		auth.RequireInternalMethods(false, server.OpsMethods...),
	))
	practicev1.RegisterPracticeOpsServiceServer(gs, server.NewOpsServer(nil))
	go func() { _ = gs.Serve(lis) }()
	t.Cleanup(gs.Stop)
	conn, err := grpc.NewClient("passthrough:///bufnet",
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) { return lis.DialContext(ctx) }),
		grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	cli := practicev1.NewPracticeOpsServiceClient(conn)

	withToken := func(tok string) context.Context {
		return metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", "Bearer "+tok))
	}
	access, _, _, err := mgr.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	internal, _ := mgr.IssueInternal("admin-tool", "practice", uuid.New())

	// 四个 ops 方法都拒绝用户令牌
	if _, err := cli.ListFlaggedProblems(withToken(access), &practicev1.ListFlaggedProblemsRequest{}); status.Code(err) != codes.PermissionDenied {
		t.Errorf("ListFlaggedProblems user token = %v", err)
	}
	if _, err := cli.ResolveFlaggedProblem(withToken(access), &practicev1.ResolveFlaggedProblemRequest{}); status.Code(err) != codes.PermissionDenied {
		t.Errorf("ResolveFlaggedProblem user token = %v", err)
	}
	if _, err := cli.ListGradingDeadLetters(withToken(access), &practicev1.ListGradingDeadLettersRequest{}); status.Code(err) != codes.PermissionDenied {
		t.Errorf("ListGradingDeadLetters user token = %v", err)
	}
	if _, err := cli.RequeueGrading(withToken(access), &practicev1.RequeueGradingRequest{}); status.Code(err) != codes.PermissionDenied {
		t.Errorf("RequeueGrading user token = %v", err)
	}

	// internal 令牌过闸，到达 handler 的入参校验
	if _, err := cli.ResolveFlaggedProblem(withToken(internal), &practicev1.ResolveFlaggedProblemRequest{ProblemId: "bad"}); status.Code(err) != codes.InvalidArgument {
		t.Errorf("bad problem_id = %v", err)
	}
	if _, err := cli.ResolveFlaggedProblem(withToken(internal), &practicev1.ResolveFlaggedProblemRequest{ProblemId: uuid.NewString()}); status.Code(err) != codes.InvalidArgument {
		t.Errorf("missing resolution = %v", err)
	}
	if _, err := cli.RequeueGrading(withToken(internal), &practicev1.RequeueGradingRequest{AttemptId: "bad"}); status.Code(err) != codes.InvalidArgument {
		t.Errorf("bad attempt_id = %v", err)
	}
}
