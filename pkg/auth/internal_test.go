package auth

import (
	"context"
	"strings"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

func TestInternalTokenRoundTrip(t *testing.T) {
	m := NewManager("test-secret", "mistake-app")
	uid := uuid.New()

	tok, err := m.IssueInternal("practice-svc", "mistake", uid)
	if err != nil {
		t.Fatalf("IssueInternal: %v", err)
	}
	claims, err := m.ParseServer(tok)
	if err != nil {
		t.Fatalf("ParseServer: %v", err)
	}
	if claims.Type != TokenInternal || claims.Service != "practice-svc" || claims.UserID != uid {
		t.Errorf("内部令牌 claims 不匹配: %+v", claims)
	}
	if claims.Aud != "mistake" {
		t.Errorf("内部令牌 aud 应为 mistake: %+v", claims)
	}

	// 纯服务级调用（无代行用户）
	tok2, err := m.IssueInternal("stats-svc", "llmgateway", uuid.Nil)
	if err != nil {
		t.Fatal(err)
	}
	c2, err := m.ParseServer(tok2)
	if err != nil || c2.UserID != uuid.Nil || c2.Service != "stats-svc" || c2.Aud != "llmgateway" {
		t.Errorf("纯服务级内部令牌: %+v, %v", c2, err)
	}

	// 内部令牌不能按 access 类型通过（防类型混淆）
	if _, err := m.Parse(tok, TokenAccess); err == nil {
		t.Error("internal 不应通过 access 校验")
	}
	// refresh 不得进入服务端入口
	_, refresh, _, err := m.Issue(uuid.New(), uuid.New())
	if err != nil {
		t.Fatal(err)
	}
	if _, err := m.ParseServer(refresh); err == nil {
		t.Error("refresh 不应通过 ParseServer")
	}
	// 错误密钥必须拒绝
	other := NewManager("wrong-secret", "mistake-app")
	if _, err := other.ParseServer(tok); err == nil {
		t.Error("错误密钥不应通过校验")
	}
}

func TestAppendInternalCall(t *testing.T) {
	uid := uuid.New()

	// 有密钥：注入 Bearer 内部令牌，且可被 ParseServer 验证
	m := NewManager("test-secret", "mistake-app")
	ctx := m.AppendInternalCall(context.Background(), "export-svc", "mistake", uid)
	md, ok := metadata.FromOutgoingContext(ctx)
	if !ok {
		t.Fatal("应有出站 metadata")
	}
	auth := md.Get("authorization")
	if len(auth) != 1 || !strings.HasPrefix(auth[0], "Bearer ") {
		t.Fatalf("应注入 Bearer 令牌: %v", auth)
	}
	claims, err := m.ParseServer(strings.TrimPrefix(auth[0], "Bearer "))
	if err != nil || claims.UserID != uid || claims.Service != "export-svc" || claims.Aud != "mistake" {
		t.Errorf("注入的令牌无法验证: %+v, %v", claims, err)
	}

	// 无密钥（开发模式）：回退 x-user-id，与拦截器 devMode 对齐
	dev := NewManager("", "mistake-app")
	ctx2 := dev.AppendInternalCall(context.Background(), "export-svc", "mistake", uid)
	md2, _ := metadata.FromOutgoingContext(ctx2)
	if got := md2.Get("x-user-id"); len(got) != 1 || got[0] != uid.String() {
		t.Errorf("开发模式应回退 x-user-id: %v", got)
	}
	// nil Manager 同样回退（测试注入场景）
	var nilMgr *Manager
	ctx3 := nilMgr.AppendInternalCall(context.Background(), "export-svc", "mistake", uid)
	md3, _ := metadata.FromOutgoingContext(ctx3)
	if got := md3.Get("x-user-id"); len(got) != 1 {
		t.Errorf("nil Manager 应回退 x-user-id: %v", got)
	}
}

// internal-only 拦截器：internal 令牌放行；access/refresh/无凭据拒绝；
// dev 模式 x-user-id 回退放行。
func TestUnaryInternalInterceptor(t *testing.T) {
	m := NewManager("test-secret-32-bytes-padded-xxxx", "mistake-app")
	ok := func(ctx context.Context, req any, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (any, error) {
		return UnaryInternalInterceptor(m, false, "llmgateway")(ctx, req, info, handler)
	}
	handler := func(ctx context.Context, req any) (any, error) { return "ok", nil }
	info := &grpc.UnaryServerInfo{FullMethod: "/llmgateway.v1.LLMGatewayService/Chat"}

	// internal 令牌放行
	tok, _ := m.IssueInternal("practice-svc", "llmgateway", uuid.Nil)
	ctx := metadata.NewIncomingContext(context.Background(), metadata.Pairs("authorization", "Bearer "+tok))
	if _, err := ok(ctx, nil, info, handler); err != nil {
		t.Errorf("internal 令牌应放行: %v", err)
	}

	// access 令牌拒绝（终端用户不可直连成本敏感内部服务）
	access, _, _, _ := m.Issue(uuid.New(), uuid.New())
	ctx = metadata.NewIncomingContext(context.Background(), metadata.Pairs("authorization", "Bearer "+access))
	if _, err := ok(ctx, nil, info, handler); err == nil {
		t.Error("access 令牌不应放行 internal-only 服务")
	}

	// 无凭据拒绝
	if _, err := ok(context.Background(), nil, info, handler); err == nil {
		t.Error("无凭据应拒绝")
	}

	// dev 模式 x-user-id 回退放行
	dev := UnaryInternalInterceptor(NewManager("", "mistake-app"), true, "llmgateway")
	ctx = metadata.NewIncomingContext(context.Background(), metadata.Pairs("x-user-id", uuid.NewString()))
	if _, err := dev(ctx, nil, info, handler); err != nil {
		t.Errorf("dev x-user-id 应放行: %v", err)
	}
}

// aud 约束：internal 令牌 aud 必须等于接收方服务名。
// 匹配放行；不匹配/缺失非 dev 拒绝（Unauthenticated）；dev 模式记日志放行；
// 用户 access 令牌无 aud，不受影响。
func TestInternalAudienceEnforcement(t *testing.T) {
	m := NewManager("test-secret-32-bytes-padded-xxxx", "mistake-app")
	handler := func(ctx context.Context, req any) (any, error) { return "ok", nil }
	info := &grpc.UnaryServerInfo{FullMethod: "/mistake.v1.MistakeService/ListMistakes"}
	withToken := func(tok string) context.Context {
		return metadata.NewIncomingContext(context.Background(), metadata.Pairs("authorization", "Bearer "+tok))
	}
	codeOf := func(err error) codes.Code { return status.Code(err) }

	// --- UnaryInterceptor（通用服务入口） ---
	unary := UnaryInterceptor(m, false, "mistake")

	// aud 匹配 → 放行
	good, _ := m.IssueInternal("export-svc", "mistake", uuid.New())
	if _, err := unary(withToken(good), nil, info, handler); err != nil {
		t.Errorf("aud 匹配应放行: %v", err)
	}
	// aud 不匹配（其他服务的令牌）→ Unauthenticated
	wrong, _ := m.IssueInternal("export-svc", "review", uuid.New())
	if _, err := unary(withToken(wrong), nil, info, handler); codeOf(err) != codes.Unauthenticated {
		t.Errorf("aud 不匹配应 Unauthenticated, got %v", err)
	}
	// aud 缺失 → 非 dev 拒绝
	noAud, _ := m.IssueInternal("export-svc", "", uuid.New())
	if _, err := unary(withToken(noAud), nil, info, handler); codeOf(err) != codes.Unauthenticated {
		t.Errorf("aud 缺失应 Unauthenticated, got %v", err)
	}
	// 用户 access 令牌无 aud → 不受影响
	access, _, _, _ := m.Issue(uuid.New(), uuid.New())
	if _, err := unary(withToken(access), nil, info, handler); err != nil {
		t.Errorf("access 令牌不应受 aud 约束: %v", err)
	}
	// dev 模式：aud 不匹配/缺失记日志放行
	devUnary := UnaryInterceptor(m, true, "mistake")
	if _, err := devUnary(withToken(wrong), nil, info, handler); err != nil {
		t.Errorf("dev 模式 aud 不匹配应放行: %v", err)
	}
	if _, err := devUnary(withToken(noAud), nil, info, handler); err != nil {
		t.Errorf("dev 模式 aud 缺失应放行: %v", err)
	}

	// --- UnaryInternalInterceptor（llm-gateway 内部专用入口） ---
	internal := UnaryInternalInterceptor(m, false, "llmgateway")
	llmTok, _ := m.IssueInternal("practice-svc", "llmgateway", uuid.Nil)
	if _, err := internal(withToken(llmTok), nil, info, handler); err != nil {
		t.Errorf("llmgateway aud 匹配应放行: %v", err)
	}
	if _, err := internal(withToken(good), nil, info, handler); codeOf(err) != codes.Unauthenticated {
		t.Errorf("llmgateway 收到 aud=mistake 令牌应 Unauthenticated, got %v", err)
	}
	devInternal := UnaryInternalInterceptor(m, true, "llmgateway")
	if _, err := devInternal(withToken(good), nil, info, handler); err != nil {
		t.Errorf("dev 模式 aud 不匹配应放行: %v", err)
	}
}

// 方法级 internal-only 闸门：SendPush 等方法拒绝 access 令牌、放行 internal；
// dev 回退（无类型 claims）在 devMode 下放行、非 dev 拒绝。
func TestRequireInternalMethods(t *testing.T) {
	const sendPush = "/notification.v1.NotificationService/SendPush"
	const other = "/notification.v1.NotificationService/RegisterPushToken"
	handler := func(ctx context.Context, req any) (any, error) { return "ok", nil }

	// internal 令牌放行
	gate := RequireInternalMethods(false, sendPush)
	ctx := ContextWithClaims(context.Background(), &Claims{Type: TokenInternal, Service: "ocr-svc"})
	if _, err := gate(ctx, nil, &grpc.UnaryServerInfo{FullMethod: sendPush}, handler); err != nil {
		t.Errorf("internal 应放行: %v", err)
	}
	// access 令牌拒绝
	ctx = ContextWithClaims(context.Background(), &Claims{Type: TokenAccess, UserID: uuid.New()})
	if _, err := gate(ctx, nil, &grpc.UnaryServerInfo{FullMethod: sendPush}, handler); err == nil {
		t.Error("access 令牌不应调用 SendPush")
	}
	// 未列出方法不受影响
	if _, err := gate(ctx, nil, &grpc.UnaryServerInfo{FullMethod: other}, handler); err != nil {
		t.Errorf("未列出方法应放行: %v", err)
	}
	// dev 回退：无类型 claims 仅 devMode 放行
	devCtx := ContextWithClaims(context.Background(), &Claims{UserID: uuid.New()})
	if _, err := gate(devCtx, nil, &grpc.UnaryServerInfo{FullMethod: sendPush}, handler); err == nil {
		t.Error("非 dev 模式无类型 claims 应拒绝")
	}
	if _, err := RequireInternalMethods(true, sendPush)(devCtx, nil, &grpc.UnaryServerInfo{FullMethod: sendPush}, handler); err != nil {
		t.Errorf("dev 模式回退应放行: %v", err)
	}
}
