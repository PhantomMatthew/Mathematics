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

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/server"
)

// 内部方法闸门：按 main 的真实拦截器链（UnaryInterceptor + RequireInternalMethods）与真实 handler 验证。
// 用户 access token 调内部方法被闸门拒绝；调用方服务不符时被 handler 拒绝；
// practice-svc 的快照请求过闸后到达 handler；用户方法不受闸影响。
// 所有断言路径都在访问数据库之前返回（pool 为 nil）。
func TestInternalMethodGate(t *testing.T) {
	t.Setenv(competition.EnabledStagesEnv, "")
	mgr := auth.NewManager("test-secret-32-bytes-padded-xxxx", "mistake-app")
	lis := bufconn.Listen(1024 * 1024)
	gs := grpc.NewServer(grpc.ChainUnaryInterceptor(
		auth.UnaryInterceptor(mgr, false, "knowledge"),
		auth.RequireInternalMethods(false, internalOnlyMethods...),
	))
	knowledgev1.RegisterKnowledgeServiceServer(gs, server.NewKnowledgeServer(nil, nil))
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
	cli := knowledgev1.NewKnowledgeServiceClient(conn)

	withToken := func(tok string) context.Context {
		return metadata.NewOutgoingContext(context.Background(), metadata.Pairs("authorization", "Bearer "+tok))
	}
	student := uuid.New()
	access, _, _, err := mgr.Issue(student, uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	fromPractice, _ := mgr.IssueInternal("practice-svc", "knowledge", student)
	fromOCR, _ := mgr.IssueInternal("ocr-svc", "knowledge", student)
	practiceWrongAud, _ := mgr.IssueInternal("practice-svc", "mistake", student)

	snapshotReq := &knowledgev1.GetContentSnapshotRequest{PaperId: uuid.NewString(), PaperRevision: 1}

	if _, err := cli.MirrorCompetitionTags(withToken(access), &knowledgev1.MirrorCompetitionTagsRequest{}); status.Code(err) != codes.PermissionDenied {
		t.Errorf("access token MirrorCompetitionTags: want PermissionDenied, got %v", err)
	}
	if _, err := cli.GetContentSnapshot(withToken(access), snapshotReq); status.Code(err) != codes.PermissionDenied {
		t.Errorf("access token GetContentSnapshot: want PermissionDenied, got %v", err)
	}
	if _, err := cli.MirrorCompetitionTags(withToken(fromPractice), &knowledgev1.MirrorCompetitionTagsRequest{}); status.Code(err) != codes.PermissionDenied {
		t.Errorf("practice-svc MirrorCompetitionTags: want PermissionDenied, got %v", err)
	}
	if _, err := cli.GetContentSnapshot(withToken(fromOCR), snapshotReq); status.Code(err) != codes.PermissionDenied {
		t.Errorf("ocr-svc GetContentSnapshot: want PermissionDenied, got %v", err)
	}
	if _, err := cli.GetContentSnapshot(withToken(practiceWrongAud), snapshotReq); status.Code(err) != codes.Unauthenticated {
		t.Errorf("aud=mistake token: want Unauthenticated, got %v", err)
	}
	if _, err := cli.GetContentSnapshot(withToken(fromPractice), snapshotReq); status.Code(err) != codes.Unavailable {
		t.Errorf("practice-svc GetContentSnapshot should pass the gate, got %v", err)
	}

	resp, err := cli.ListCompetitionTracks(withToken(access), &knowledgev1.ListCompetitionTracksRequest{})
	if err != nil {
		t.Fatalf("user ListCompetitionTracks should not be gated: %v", err)
	}
	if resp.Access.GetAllowed() || resp.Access.GetReason() != competition.ReasonDisabled {
		t.Errorf("disabled deployment access = %+v", resp.Access)
	}
}
