package server_test

// 冒烟测试：bufconn fake 上游，不依赖 DB/网络，ungated 可跑。
// 覆盖：登录 happy path 与错误映射、sync push/pull 的 bytes↔JSON 转换与 scope 路由、
// catalog 展开与 ETag/304、uploads roundtrip 与安全防护、身份头透传、协议版本拒绝。

import (
	"bytes"
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"
	"google.golang.org/protobuf/types/known/timestamppb"

	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	notificationv1 "github.com/phantommatthew/mathematics/gen/notification/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/gateway/internal/server"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// ---------- bufconn fake 基建 ----------

func dialBufconn(t *testing.T, register func(*grpc.Server)) *grpc.ClientConn {
	t.Helper()
	lis := bufconn.Listen(1024 * 1024)
	gs := grpc.NewServer()
	register(gs)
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
	return conn
}

// fakeUserSvc 记录 Login/GetMe 的入站 metadata 与最近 Login 请求。
type fakeUserSvc struct {
	userv1.UnimplementedUserServiceServer
	mu           sync.Mutex
	loginErr     error
	lastMD       metadata.MD
	lastLoginReq *userv1.LoginRequest
}

func (f *fakeUserSvc) Family(_ context.Context, req *userv1.FamilyRequest) (*userv1.FamilyResponse, error) {
	if req.Operation != "session.check" {
		return nil, status.Error(codes.Unimplemented, "unexpected family operation")
	}
	return &userv1.FamilyResponse{Payload: []byte(`{"valid":true}`)}, nil
}

func (f *fakeUserSvc) Login(ctx context.Context, req *userv1.LoginRequest) (*userv1.LoginResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.lastMD, _ = metadata.FromIncomingContext(ctx)
	f.lastLoginReq = req
	if f.loginErr != nil {
		return nil, f.loginErr
	}
	return &userv1.LoginResponse{
		AccessToken:      "acc-token",
		AccessTokenTtlS:  7200,
		RefreshToken:     "ref-token",
		RefreshTokenTtlS: 2592000,
		User:             &userv1.User{Id: "018f3c2a-0000-7000-8000-000000000001", Nickname: "小明"},
	}, nil
}

func (f *fakeUserSvc) GetMe(ctx context.Context, _ *userv1.GetMeRequest) (*userv1.User, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.lastMD, _ = metadata.FromIncomingContext(ctx)
	return &userv1.User{Id: "018f3c2a-0000-7000-8000-000000000001"}, nil
}

func (f *fakeUserSvc) md() metadata.MD {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.lastMD
}

func (f *fakeUserSvc) loginReq() *userv1.LoginRequest {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.lastLoginReq
}

type fakeMistakeSvc struct {
	mistakev1.UnimplementedMistakeServiceServer
	mu      sync.Mutex
	pushReq *mistakev1.SyncPushRequest
	pullErr error
	lastMD  metadata.MD
}

func (f *fakeMistakeSvc) SyncPush(ctx context.Context, req *mistakev1.SyncPushRequest) (*mistakev1.SyncPushResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.pushReq = req
	f.lastMD, _ = metadata.FromIncomingContext(ctx)
	return &mistakev1.SyncPushResponse{
		Results: []*mistakev1.MutationResult{
			{MutationId: req.Mutations[0].MutationId, Status: "applied", EntityId: req.Mutations[0].EntityId, SyncSeq: 100},
			{MutationId: "m-conflict", Status: "conflict", EntityId: "e-2", SyncSeq: 101,
				ServerVersion: []byte(`{"id":"e-2","subject_id":1,"content":{"stem_text":"服务端版本"}}`)},
		},
		ServerTime: timestamppb.New(time.Date(2026, 10, 10, 8, 30, 1, 0, time.UTC)),
	}, nil
}

func (f *fakeMistakeSvc) SyncPull(ctx context.Context, req *mistakev1.SyncPullRequest) (*mistakev1.SyncPullResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.pullErr != nil {
		return nil, f.pullErr
	}
	return &mistakev1.SyncPullResponse{
		Changes: []*mistakev1.Change{
			{SyncSeq: 10232, EntityType: "mistake", EntityId: "7c9e6679-0000-7000-8000-000000000001",
				Op: "upsert", UpdatedAt: timestamppb.New(time.Date(2026, 10, 10, 8, 31, 0, 0, time.UTC)),
				Payload: []byte(`{"id":"7c9e6679-0000-7000-8000-000000000001","subject_id":1}`)},
			{SyncSeq: 10233, EntityType: "mistake", EntityId: "a1b2c3d4-0000-7000-8000-000000000002", Op: "delete"},
		},
		NextCursor: 10233,
		HasMore:    false,
		ServerTime: timestamppb.New(time.Date(2026, 10, 10, 8, 31, 2, 0, time.UTC)),
	}, nil
}

type fakeReviewSvc struct {
	reviewv1.UnimplementedReviewServiceServer
	mu      sync.Mutex
	pushReq *reviewv1.SyncPushRequest
}

func (f *fakeReviewSvc) SyncPush(ctx context.Context, req *reviewv1.SyncPushRequest) (*reviewv1.SyncPushResponse, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.pushReq = req
	return &reviewv1.SyncPushResponse{
		Results: []*reviewv1.MutationResult{{MutationId: req.Mutations[0].MutationId, Status: "applied", SyncSeq: 55}},
	}, nil
}

type fakePracticeSvc struct {
	practicev1.UnimplementedPracticeServiceServer
}

func (f *fakePracticeSvc) GetResult(_ context.Context, req *practicev1.GetResultRequest) (*practicev1.GetResultResponse, error) {
	correct := false
	ratio, earned, total := 0.5, 0.5, int32(1)
	return &practicev1.GetResultResponse{
		Set:    &practicev1.PracticeSet{Id: req.Id, Status: practicev1.PracticeSetStatus_FINISHED},
		Earned: &earned, Total: &total,
		Items: []*practicev1.PracticeResultItem{
			{ItemId: "graded", IsCorrect: &correct, GradedBy: "LLM", GradingComment: "遗漏 x<0 的情况；<b>仅文本</b>\n请补充",
				ScoreRatio: &ratio, Rubric: []*practicev1.RubricPoint{{Point: "列式", Awarded: true, Reason: "对"}, {Point: "结论"}}},
			{ItemId: "legacy", IsCorrect: &correct, GradedBy: "LLM"},
			{ItemId: "objective", IsCorrect: &correct, GradedBy: "AUTO"},
			{ItemId: "pending"},
		},
	}, nil
}

func TestPracticeResultGradingCommentREST(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})
	rec := doReq(t, h, http.MethodGet, "/practice/sets/018f3c2a-0000-7000-8000-000000000001/result", nil,
		map[string]string{"X-User-Id": "018f3c2a-0000-7000-8000-000000000002"})
	if rec.Code != http.StatusOK {
		t.Fatalf("result status=%d body=%s", rec.Code, rec.Body)
	}
	var body struct {
		Items  []map[string]any `json:"items"`
		Earned *float64         `json:"earned"`
		Total  *int             `json:"total"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if len(body.Items) != 4 {
		t.Fatalf("expected 4 result items: %s", rec.Body)
	}
	if body.Earned == nil || *body.Earned != 0.5 || body.Total == nil || *body.Total != 1 {
		t.Fatalf("earned/total missing: %s", rec.Body)
	}
	if body.Items[0]["score_ratio"] != 0.5 {
		t.Fatalf("score_ratio missing: %v", body.Items[0])
	}
	if rub, _ := body.Items[0]["rubric"].([]any); len(rub) != 2 || rub[0].(map[string]any)["awarded"] != true {
		t.Fatalf("rubric missing: %v", body.Items[0]["rubric"])
	}
	for _, item := range body.Items[1:] {
		if _, present := item["score_ratio"]; present {
			t.Fatalf("ungraded-by-partial items must omit score_ratio: %v", item)
		}
	}
	if got := body.Items[0]["grading_comment"]; got != "遗漏 x<0 的情况；<b>仅文本</b>\n请补充" {
		t.Fatalf("plain-text feedback lost or transformed: %v", got)
	}
	if got := body.Items[0]["is_correct"]; got != false {
		t.Fatalf("false grade changed: %v", got)
	}
	for _, item := range body.Items[1:] {
		if _, present := item["grading_comment"]; present {
			t.Fatalf("blank/legacy/objective/pending response must omit grading_comment: %v", item)
		}
	}
	if body.Items[3]["is_correct"] != nil {
		t.Fatal("pending is_correct must remain null")
	}
}

type fakeKnowledgeSvc struct {
	knowledgev1.UnimplementedKnowledgeServiceServer
	version  int64
	etag     string
	payload  []byte
	diff     bool // true = payload 是增量 diff（full_snapshot=false），false = 全量快照
	metadata *knowledgev1.CurriculumMetadata
}

func (f *fakeKnowledgeSvc) CatalogPull(_ context.Context, req *knowledgev1.CatalogPullRequest) (*knowledgev1.CatalogPullResponse, error) {
	resp := &knowledgev1.CatalogPullResponse{Version: f.version, Etag: f.etag}
	if req.Version >= f.version {
		return resp, nil // 版本未变：空 payload
	}
	resp.FullSnapshot = !f.diff
	resp.Payload = f.payload
	return resp, nil
}

func (f *fakeKnowledgeSvc) ListCurricula(_ context.Context, req *knowledgev1.ListCurriculaRequest) (*knowledgev1.ListCurriculaResponse, error) {
	stage := req.Stage
	if stage == "" {
		stage = "junior"
	}
	return &knowledgev1.ListCurriculaResponse{Curricula: []*knowledgev1.Curriculum{
		{Id: 3, SubjectId: req.SubjectId, Code: stage + "-rjb", Name: "人教版初中", Publisher: "人教社", Stage: stage, Metadata: f.metadata},
	}}, nil
}

func (f *fakeKnowledgeSvc) GetUserCurricula(context.Context, *knowledgev1.GetUserCurriculaRequest) (*knowledgev1.GetUserCurriculaResponse, error) {
	return &knowledgev1.GetUserCurriculaResponse{Selections: []*knowledgev1.UserCurriculum{{SubjectId: 1, CurriculumId: 3}}}, nil
}

func (f *fakeKnowledgeSvc) SetUserCurriculum(_ context.Context, req *knowledgev1.SetUserCurriculumRequest) (*knowledgev1.GetUserCurriculaResponse, error) {
	return &knowledgev1.GetUserCurriculaResponse{Selections: []*knowledgev1.UserCurriculum{
		{SubjectId: req.SubjectId, CurriculumId: req.CurriculumId}}}, nil
}

func (f *fakeKnowledgeSvc) GetKpMappings(_ context.Context, req *knowledgev1.GetKpMappingsRequest) (*knowledgev1.GetKpMappingsResponse, error) {
	return &knowledgev1.GetKpMappingsResponse{KpId: req.Id, Mappings: []*knowledgev1.KpMapping{
		{Kp: &knowledgev1.KnowledgePoint{Id: 202, Name: "一元二次方程", CurriculumId: 4}, Relation: "EQUIVALENT", Weight: 1},
	}}, nil
}

func (f *fakeKnowledgeSvc) GetTree(_ context.Context, req *knowledgev1.GetTreeRequest) (*knowledgev1.GetTreeResponse, error) {
	return &knowledgev1.GetTreeResponse{SubjectId: req.SubjectId, CatalogVersion: 12, CurriculumId: req.CurriculumId}, nil
}

type fakeStatsSvc struct {
	statsv1.UnimplementedStatsServiceServer
}
type fakeExportSvc struct {
	exportv1.UnimplementedExportServiceServer
}

// newGateway 起 bufconn fakes + 网关 handler。
func newGateway(t *testing.T, user *fakeUserSvc, mistake *fakeMistakeSvc, review *fakeReviewSvc, knowledge *fakeKnowledgeSvc, notifications ...notificationv1.NotificationServiceServer) http.Handler {
	t.Helper()
	conns := []grpc.ClientConnInterface{
		dialBufconn(t, func(gs *grpc.Server) { userv1.RegisterUserServiceServer(gs, user) }),
		dialBufconn(t, func(gs *grpc.Server) { mistakev1.RegisterMistakeServiceServer(gs, mistake) }),
		dialBufconn(t, func(gs *grpc.Server) { reviewv1.RegisterReviewServiceServer(gs, review) }),
		dialBufconn(t, func(gs *grpc.Server) { practicev1.RegisterPracticeServiceServer(gs, &fakePracticeSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { knowledgev1.RegisterKnowledgeServiceServer(gs, knowledge) }),
		dialBufconn(t, func(gs *grpc.Server) { statsv1.RegisterStatsServiceServer(gs, &fakeStatsSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { exportv1.RegisterExportServiceServer(gs, &fakeExportSvc{}) }),
	}
	if len(notifications) > 0 {
		conns = append(conns, dialBufconn(t, func(gs *grpc.Server) {
			notificationv1.RegisterNotificationServiceServer(gs, notifications[0])
		}))
	}
	up := upstream.NewFromConns(conns[0], conns[1], conns[2], conns[3], conns[4], conns[5], conns[6], conns[7:]...)
	store := &uploads.Store{Dir: t.TempDir(), PublicBase: "http://localhost:9080"}
	// 冒烟测试显式开 dev 模式（X-User-Id 假身份回退，对应 AUTH_DEV_MODE=true）
	return server.New(up, store, server.WithAuth(auth.NewManager("", "mistake-app"), true)).Handler()
}

func doReq(t *testing.T, h http.Handler, method, path string, body []byte, headers map[string]string) *httptest.ResponseRecorder {
	t.Helper()
	var rdr *bytes.Reader
	if body != nil {
		rdr = bytes.NewReader(body)
	} else {
		rdr = bytes.NewReader(nil)
	}
	req := httptest.NewRequest(method, path, rdr)
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

var syncHeaders = map[string]string{
	"X-Protocol-Version": "1",
	"X-Device-Id":        "018f3c2a-0000-7000-8000-00000000d3v1",
	"Authorization":      "Bearer test-token",
	"X-User-Id":          "018f3c2a-0000-7000-8000-0000000000u1",
}

// ---------- 1. 登录 happy path + 错误映射 ----------

func TestLoginHappyPath(t *testing.T) {
	user := &fakeUserSvc{}
	h := newGateway(t, user, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})

	rec := doReq(t, h, "POST", "/auth/login",
		[]byte(`{"phone":"13800138000","code":"123456","device_id":"018f3c2a-0000-7000-8000-0000000000d1"}`), nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("login status = %d, body = %s", rec.Code, rec.Body)
	}
	var body struct {
		AccessToken     string `json:"access_token"`
		AccessTokenTTLS int    `json:"access_token_ttl_s"`
		RefreshToken    string `json:"refresh_token"`
		User            struct {
			ID       string `json:"id"`
			Nickname string `json:"nickname"`
		} `json:"user"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if body.AccessToken != "acc-token" || body.AccessTokenTTLS != 7200 || body.User.Nickname != "小明" {
		t.Fatalf("unexpected token pair: %s", rec.Body)
	}
	if rec.Header().Get("X-Request-Id") == "" {
		t.Fatal("缺少 X-Request-Id 响应头")
	}
}

// ACCOUNT_COOLING（FailedPrecondition，注销冷静期可恢复信号）→ 409 + 扁平错误体；
// confirm_restore 请求字段透传到上游 LoginRequest。
func TestLoginAccountCooling(t *testing.T) {
	user := &fakeUserSvc{loginErr: status.Error(codes.FailedPrecondition,
		"ACCOUNT_COOLING: 账号在注销冷静期（剩余 12 天），确认恢复请重试")}
	h := newGateway(t, user, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})

	rec := doReq(t, h, "POST", "/auth/login",
		[]byte(`{"phone":"13800138000","code":"123456","device_id":"d","confirm_restore":true}`), nil)
	if rec.Code != http.StatusConflict {
		t.Fatalf("ACCOUNT_COOLING status = %d, want 409 (body %s)", rec.Code, rec.Body)
	}
	var errBody struct {
		Code      string `json:"code"`
		Message   string `json:"message"`
		RequestID string `json:"request_id"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &errBody); err != nil {
		t.Fatalf("decode err body: %v", err)
	}
	if errBody.Code != "ACCOUNT_COOLING" || !strings.Contains(errBody.Message, "剩余 12 天") || errBody.RequestID == "" {
		t.Fatalf("409 错误体不符: %s", rec.Body)
	}
	req := user.loginReq()
	if req == nil || !req.ConfirmRestore {
		t.Fatalf("confirm_restore 未透传到上游: %+v", req)
	}
}

func TestErrorMapping(t *testing.T) {
	user := &fakeUserSvc{loginErr: status.Error(codes.Unauthenticated, "CODE_INVALID: 验证码错误")}
	mistake := &fakeMistakeSvc{}
	h := newGateway(t, user, mistake, &fakeReviewSvc{}, &fakeKnowledgeSvc{})

	// CODE_INVALID（Unauthenticated）→ 401 + 扁平错误体
	rec := doReq(t, h, "POST", "/auth/login",
		[]byte(`{"phone":"13800138000","code":"000000","device_id":"d"}`), nil)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("status = %d, want 401", rec.Code)
	}
	var errBody struct {
		Code      string `json:"code"`
		Message   string `json:"message"`
		RequestID string `json:"request_id"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &errBody); err != nil {
		t.Fatalf("decode err body: %v", err)
	}
	if errBody.Code != "CODE_INVALID" || errBody.Message != "验证码错误" || errBody.RequestID == "" {
		t.Fatalf("错误体不符: %s", rec.Body)
	}

	// gRPC code → HTTP 映射表（经 /sync/pull 触发上游错误）
	cases := []struct {
		grpcCode codes.Code
		msg      string
		wantHTTP int
		wantCode string
	}{
		{codes.InvalidArgument, "BAD_CURSOR: 游标非法", 400, "BAD_CURSOR"},
		{codes.Unauthenticated, "TOKEN_EXPIRED: 令牌失效", 401, "TOKEN_EXPIRED"},
		{codes.PermissionDenied, "TOO_MANY_ATTEMPTS: 次数过多", 403, "TOO_MANY_ATTEMPTS"},
		{codes.NotFound, "mistake not found", 404, "NOT_FOUND"}, // 无前缀 → gRPC code 名
		{codes.FailedPrecondition, "CODE_CONSUMED: 已使用", 409, "CODE_CONSUMED"},
		{codes.AlreadyExists, "DUP: 重复", 409, "DUP"},
		{codes.ResourceExhausted, "BATCH_TOO_LARGE: max 200 mutations", 413, "BATCH_TOO_LARGE"},
		{codes.ResourceExhausted, "QUOTA_EXCEEDED: 今日次数用尽", 402, "QUOTA_EXCEEDED"},
		{codes.ResourceExhausted, "RATE_LIMITED: 慢一点", 429, "RATE_LIMITED"},
		{codes.Unavailable, "upstream down", 503, "UNAVAILABLE"},
		{codes.DeadlineExceeded, "slow", 504, "DEADLINE_EXCEEDED"},
		{codes.Internal, "boom", 500, "INTERNAL"},
	}
	for _, tc := range cases {
		mistake.mu.Lock()
		mistake.pullErr = status.Error(tc.grpcCode, tc.msg)
		mistake.mu.Unlock()
		rec := doReq(t, h, "GET", "/sync/pull?scope=user_data&cursor=5", nil, syncHeaders)
		if rec.Code != tc.wantHTTP {
			t.Fatalf("%s: status = %d, want %d (body %s)", tc.msg, rec.Code, tc.wantHTTP, rec.Body)
		}
		var eb struct {
			Code string `json:"code"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &eb)
		if eb.Code != tc.wantCode {
			t.Fatalf("%s: code = %q, want %q", tc.msg, eb.Code, tc.wantCode)
		}
	}

	// H3：Internal 不透传上游细节——message 固定文案，响应体不含 pgx 原文
	mistake.mu.Lock()
	mistake.pullErr = status.Error(codes.Internal, `pq: relation "mistakes" does not exist (SQLSTATE 42P01)`)
	mistake.mu.Unlock()
	rec = doReq(t, h, "GET", "/sync/pull?scope=user_data&cursor=5", nil, syncHeaders)
	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("Internal status = %d, want 500", rec.Code)
	}
	if !strings.Contains(rec.Body.String(), "服务内部错误") ||
		strings.Contains(rec.Body.String(), "SQLSTATE") {
		t.Fatalf("Internal 应收口为固定文案且不泄露内部细节: %s", rec.Body)
	}

	// CURSOR_EXPIRED（FailedPrecondition 携带 min_available_seq=N）→ 410 + min_available_seq
	mistake.mu.Lock()
	mistake.pullErr = status.Error(codes.FailedPrecondition, "CURSOR_EXPIRED min_available_seq=88420")
	mistake.mu.Unlock()
	rec = doReq(t, h, "GET", "/sync/pull?scope=user_data&cursor=5", nil, syncHeaders)
	if rec.Code != http.StatusGone {
		t.Fatalf("CURSOR_EXPIRED status = %d, want 410", rec.Code)
	}
	var ce struct {
		Code            string `json:"code"`
		MinAvailableSeq int64  `json:"min_available_seq"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &ce); err != nil {
		t.Fatalf("decode 410 body: %v", err)
	}
	if ce.Code != "CURSOR_EXPIRED" || ce.MinAvailableSeq != 88420 {
		t.Fatalf("410 body 不符: %s", rec.Body)
	}
}

// ---------- 2. /sync/push：payload 内嵌对象 ↔ bytes、scope 路由、conflict 回转 ----------

func TestSyncPush(t *testing.T) {
	mistake := &fakeMistakeSvc{}
	review := &fakeReviewSvc{}
	h := newGateway(t, &fakeUserSvc{}, mistake, review, &fakeKnowledgeSvc{})

	// user_data：payload 内嵌对象 → proto bytes 原样转发；conflict 的 server_version bytes → 对象
	pushBody := `{
	  "scope": "user_data",
	  "mutations": [{
	    "mutation_id": "018f3c2a-0000-7000-8000-0000000000a1",
	    "entity_type": "mistake",
	    "entity_id": "7c9e6679-0000-7000-8000-000000000001",
	    "op": "create",
	    "base_seq": 0,
	    "client_updated_at": "2026-10-09T08:30:00+08:00",
	    "payload": {"subject_id": 1, "content": {"stem_text": "1+1=?"}}
	  }]
	}`
	rec := doReq(t, h, "POST", "/sync/push", []byte(pushBody), syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("push status = %d, body = %s", rec.Code, rec.Body)
	}

	mistake.mu.Lock()
	got := mistake.pushReq
	mistake.mu.Unlock()
	if got == nil || len(got.Mutations) != 1 {
		t.Fatalf("mistake-svc 未收到 push: %+v", got)
	}
	mu := got.Mutations[0]
	var payload map[string]any
	if err := json.Unmarshal(mu.Payload, &payload); err != nil {
		t.Fatalf("payload 应为 JSON bytes: %v", err)
	}
	if payload["subject_id"].(float64) != 1 {
		t.Fatalf("payload 内容不符: %s", mu.Payload)
	}
	if mu.ClientUpdatedAt == nil || mu.ClientUpdatedAt.AsTime().UTC().Hour() != 0 {
		t.Fatalf("client_updated_at 解析错误: %v", mu.ClientUpdatedAt)
	}

	var resp struct {
		Scope   string `json:"scope"`
		Results []struct {
			MutationID    string          `json:"mutation_id"`
			Status        string          `json:"status"`
			EntityID      string          `json:"entity_id"`
			EntityType    string          `json:"entity_type"`
			SyncSeq       int64           `json:"sync_seq"`
			ServerVersion json.RawMessage `json:"server_version"`
		} `json:"results"`
		ServerTime string `json:"server_time"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode push resp: %v", err)
	}
	if resp.Scope != "user_data" || len(resp.Results) != 2 {
		t.Fatalf("push resp 不符: %s", rec.Body)
	}
	if resp.Results[0].SyncSeq != 100 || resp.Results[0].EntityType != "mistake" {
		t.Fatalf("applied 条目不符（entity_type 应回显）: %+v", resp.Results[0])
	}
	// server_version 必须是内嵌对象而非 base64 字符串
	var sv map[string]any
	if err := json.Unmarshal(resp.Results[1].ServerVersion, &sv); err != nil || sv["subject_id"].(float64) != 1 {
		t.Fatalf("server_version 应为内嵌对象: %s", resp.Results[1].ServerVersion)
	}

	// review_data：路由到 review-svc，payload 映射为 SubmitReviewLogRequest
	reviewPush := `{
	  "scope": "review_data",
	  "mutations": [{
	    "mutation_id": "018f3c2a-0000-7000-8000-0000000000b1",
	    "entity_type": "review_logs",
	    "entity_id": "018f3c2a-0000-7000-8000-0000000000b2",
	    "op": "create",
	    "base_seq": 0,
	    "client_updated_at": "2026-10-09T08:30:00Z",
	    "payload": {"plan_id": "p-1", "mistake_id": "m-1", "grade": "REMEMBERED", "duration_ms": 1200, "reviewed_at": "2026-10-09T08:30:00Z"}
	  }]
	}`
	rec = doReq(t, h, "POST", "/sync/push", []byte(reviewPush), syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("review push status = %d, body = %s", rec.Code, rec.Body)
	}
	review.mu.Lock()
	rlog := review.pushReq.Mutations[0].Log
	review.mu.Unlock()
	if rlog.PlanId != "p-1" || rlog.Grade.String() != "REMEMBERED" || rlog.DurationMs != 1200 {
		t.Fatalf("review log 映射不符: %+v", rlog)
	}
	if rlog.Id != "018f3c2a-0000-7000-8000-0000000000b2" {
		t.Fatalf("payload 未带 id 时应以 entity_id 兜底, got %q", rlog.Id)
	}

	// catalog 仅下行 → 400
	rec = doReq(t, h, "POST", "/sync/push", []byte(`{"scope":"catalog","mutations":[{"mutation_id":"x"}]}`), syncHeaders)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("catalog push status = %d, want 400", rec.Code)
	}
}

// ---------- 3. /sync/pull：payload bytes → 对象；catalog 展开 + ETag/304 ----------

func TestSyncPullUserData(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})

	rec := doReq(t, h, "GET", "/sync/pull?scope=user_data&cursor=10231&limit=500", nil, syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("pull status = %d, body = %s", rec.Code, rec.Body)
	}
	var resp struct {
		Scope   string `json:"scope"`
		Changes []struct {
			SyncSeq    int64           `json:"sync_seq"`
			EntityType string          `json:"entity_type"`
			EntityID   string          `json:"entity_id"`
			Op         string          `json:"op"`
			UpdatedAt  string          `json:"updated_at"`
			Payload    json.RawMessage `json:"payload"`
		} `json:"changes"`
		NextCursor int64  `json:"next_cursor"`
		HasMore    bool   `json:"has_more"`
		ServerTime string `json:"server_time"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode pull resp: %v", err)
	}
	if len(resp.Changes) != 2 || resp.NextCursor != 10233 {
		t.Fatalf("pull resp 不符: %s", rec.Body)
	}
	// payload 必须是内嵌对象（不是 base64 字符串）
	var p map[string]any
	if err := json.Unmarshal(resp.Changes[0].Payload, &p); err != nil || p["subject_id"].(float64) != 1 {
		t.Fatalf("change payload 应为内嵌对象: %s", resp.Changes[0].Payload)
	}
	if resp.Changes[1].Op != "delete" || len(resp.Changes[1].Payload) != 0 {
		t.Fatalf("delete 条目不应带 payload: %+v", resp.Changes[1])
	}
}

func TestSyncPullCatalog(t *testing.T) {
	snapshot, _ := json.Marshal(map[string]any{
		"subjects":         []map[string]any{{"id": 1, "name": "数学"}},
		"knowledge_points": []map[string]any{{"id": 101, "name": "一元二次方程", "subject_id": 1}},
		"knowledge_edges":  []map[string]any{{"id": 5, "from_kp": 1, "to_kp": 101, "type": "PREREQUISITE"}},
		"curricula":        []map[string]any{{"id": 3, "subject_id": 1, "code": "junior-rjb"}},
		"kp_mappings":      []map[string]any{{"id": 8, "from_kp": 101, "to_kp": 202, "relation": "EQUIVALENT"}},
	})
	knowledge := &fakeKnowledgeSvc{version: 12, etag: `"catalog-v12"`, payload: snapshot}
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, knowledge)

	rec := doReq(t, h, "GET", "/sync/pull?scope=catalog&version=0", nil, syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("catalog pull status = %d, body = %s", rec.Code, rec.Body)
	}
	if etag := rec.Header().Get("ETag"); etag != `"catalog-v12"` {
		t.Fatalf("ETag = %q, want \"catalog-v12\"", etag)
	}
	var resp struct {
		Scope   string `json:"scope"`
		Changes []struct {
			SyncSeq    int64           `json:"sync_seq"`
			EntityType string          `json:"entity_type"`
			EntityID   string          `json:"entity_id"`
			Op         string          `json:"op"`
			Payload    json.RawMessage `json:"payload"`
		} `json:"changes"`
		NextCursor int64 `json:"next_cursor"`
		HasMore    bool  `json:"has_more"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode catalog resp: %v", err)
	}
	if len(resp.Changes) != 5 {
		t.Fatalf("catalog 应展开为 5 条 changes: %s", rec.Body)
	}
	// entity_id 是整数 id 的十进制字符串；sync_seq = version
	wantTypes := map[string]string{"subject": "1", "knowledge_point": "101", "knowledge_edge": "5",
		"curriculum": "3", "kp_mapping": "8"}
	for _, ch := range resp.Changes {
		if wantTypes[ch.EntityType] != ch.EntityID {
			t.Fatalf("change 不符: %+v", ch)
		}
		if ch.SyncSeq != 12 || ch.Op != "upsert" {
			t.Fatalf("sync_seq/op 不符: %+v", ch)
		}
	}
	if resp.NextCursor != 12 || resp.HasMore {
		t.Fatalf("next_cursor/has_more 不符: %+v", resp)
	}

	// If-None-Match 命中 → 304（无 body）
	headers := map[string]string{}
	for k, v := range syncHeaders {
		headers[k] = v
	}
	headers["If-None-Match"] = `"catalog-v12"`
	rec = doReq(t, h, "GET", "/sync/pull?scope=catalog&version=12", nil, headers)
	if rec.Code != http.StatusNotModified {
		t.Fatalf("If-None-Match 命中应 304, got %d", rec.Code)
	}

	// 版本未变（version >= 服务端）：空 changes + 相同 ETag
	rec = doReq(t, h, "GET", "/sync/pull?scope=catalog&version=12", nil, syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d", rec.Code)
	}
	var empty struct {
		Changes    []json.RawMessage `json:"changes"`
		NextCursor int64             `json:"next_cursor"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &empty); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(empty.Changes) != 0 || empty.NextCursor != 12 {
		t.Fatalf("版本未变应空 changes: %s", rec.Body)
	}
	if rec.Header().Get("ETag") != `"catalog-v12"` {
		t.Fatal("版本未变也应带相同 ETag")
	}
}

// catalog 增量 diff（full_snapshot=false）：knowledge-svc 组装的 changes 逐条直通，
// op=delete 无 payload，与 user_data 域同语义。
func TestSyncPullCatalogDiff(t *testing.T) {
	diffPayload, _ := json.Marshal(map[string]any{
		"changes": []map[string]any{
			{"entity_type": "subject", "entity_id": "2", "op": "upsert",
				"payload": map[string]any{"id": 2, "name": "物理"}},
			{"entity_type": "knowledge_point", "entity_id": "101", "op": "upsert",
				"payload": map[string]any{"id": 101, "name": "一元二次方程", "subject_id": 1}},
			{"entity_type": "knowledge_point", "entity_id": "102", "op": "delete"},
		},
	})
	knowledge := &fakeKnowledgeSvc{version: 13, etag: `"catalog-v13"`, payload: diffPayload, diff: true}
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, knowledge)

	rec := doReq(t, h, "GET", "/sync/pull?scope=catalog&version=12", nil, syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("catalog diff pull status = %d, body = %s", rec.Code, rec.Body)
	}
	if etag := rec.Header().Get("ETag"); etag != `"catalog-v13"` {
		t.Fatalf("ETag = %q, want \"catalog-v13\"", etag)
	}
	var resp struct {
		Changes []struct {
			SyncSeq    int64           `json:"sync_seq"`
			EntityType string          `json:"entity_type"`
			EntityID   string          `json:"entity_id"`
			Op         string          `json:"op"`
			Payload    json.RawMessage `json:"payload"`
		} `json:"changes"`
		NextCursor int64 `json:"next_cursor"`
		HasMore    bool  `json:"has_more"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
		t.Fatalf("decode catalog diff resp: %v", err)
	}
	if len(resp.Changes) != 3 {
		t.Fatalf("diff 应直通 3 条 changes: %s", rec.Body)
	}
	for i, want := range []struct{ et, eid, op string }{
		{"subject", "2", "upsert"},
		{"knowledge_point", "101", "upsert"},
		{"knowledge_point", "102", "delete"},
	} {
		c := resp.Changes[i]
		if c.EntityType != want.et || c.EntityID != want.eid || c.Op != want.op {
			t.Fatalf("changes[%d] = %+v, want %s/%s/%s", i, c, want.et, want.eid, want.op)
		}
		if c.SyncSeq != 13 {
			t.Fatalf("changes[%d] sync_seq = %d, want 13", i, c.SyncSeq)
		}
	}
	// delete 无 payload；upsert payload 原样透传为内嵌对象
	if len(resp.Changes[2].Payload) != 0 {
		t.Fatalf("delete 条目不应带 payload: %s", resp.Changes[2].Payload)
	}
	var p map[string]any
	if err := json.Unmarshal(resp.Changes[0].Payload, &p); err != nil || p["name"] != "物理" {
		t.Fatalf("upsert payload 应透传: %s", resp.Changes[0].Payload)
	}
	if resp.NextCursor != 13 || resp.HasMore {
		t.Fatalf("next_cursor/has_more 不符: %+v", resp)
	}
}

// ---------- 4. uploads：STS + PUT + GET roundtrip、穿越/跨用户拒绝 ----------

func TestUploads(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})
	uid := syncHeaders["X-User-Id"]

	// STS
	rec := doReq(t, h, "POST", "/uploads/sts", []byte(`{"purpose":"mistake_image","file_ext":"jpg"}`), syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("sts status = %d, body = %s", rec.Code, rec.Body)
	}
	var sts struct {
		Endpoint   string `json:"endpoint"`
		Bucket     string `json:"bucket"`
		ObjectKey  string `json:"object_key"`
		Credential struct {
			Method string `json:"method"`
			URL    string `json:"url"`
		} `json:"credential"`
		ExpiresAt string `json:"expires_at"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &sts); err != nil {
		t.Fatalf("decode sts: %v", err)
	}
	if sts.Bucket != "dev" || sts.Credential.Method != "PUT" ||
		!strings.HasPrefix(sts.ObjectKey, uid+"/") ||
		sts.Credential.URL != sts.Endpoint+"/"+sts.ObjectKey ||
		sts.ExpiresAt == "" {
		t.Fatalf("sts 响应不符: %s", rec.Body)
	}

	// PUT → GET roundtrip
	content := []byte("fake-jpeg-bytes")
	rec = doReq(t, h, "PUT", "/uploads/dev/"+sts.ObjectKey, content, syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("put status = %d, body = %s", rec.Code, rec.Body)
	}
	rec = doReq(t, h, "GET", "/uploads/dev/"+sts.ObjectKey, nil, syncHeaders)
	if rec.Code != http.StatusOK || !bytes.Equal(rec.Body.Bytes(), content) {
		t.Fatalf("get roundtrip 失败: %d %s", rec.Code, rec.Body)
	}
	if ct := rec.Header().Get("Content-Type"); ct != "image/jpeg" {
		t.Fatalf("Content-Type = %q, want image/jpeg", ct)
	}

	// 未鉴权 → 401
	rec = doReq(t, h, "POST", "/uploads/sts", []byte(`{"purpose":"avatar","file_ext":"png"}`), nil)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("无身份应 401, got %d", rec.Code)
	}

	// 首段非本人 user_id → 403
	otherKey := strings.Replace(sts.ObjectKey, uid, "other-user", 1)
	rec = doReq(t, h, "PUT", "/uploads/dev/"+otherKey, content, syncHeaders)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("跨用户写应 403, got %d", rec.Code)
	}

	// 路径穿越：ServeMux 会清洗 ".." 重定向（3xx），handler 层也有拒绝兜底——总之不得 200
	rec = doReq(t, h, "PUT", "/uploads/dev/"+uid+"/2026-10/../../../etc/evil.jpg", content, syncHeaders)
	if rec.Code == http.StatusOK {
		t.Fatal("路径穿越不应成功")
	}

	// 扩展名白名单：STS 拒绝 exe
	rec = doReq(t, h, "POST", "/uploads/sts", []byte(`{"purpose":"mistake_image","file_ext":"exe"}`), syncHeaders)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("非法扩展名应 400, got %d", rec.Code)
	}
}

// ---------- 5. 身份头透传 ----------

func TestMetadataPassthrough(t *testing.T) {
	user := &fakeUserSvc{}
	h := newGateway(t, user, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})

	rec := doReq(t, h, "GET", "/users/me", nil, map[string]string{
		"Authorization": "Bearer abc.def.ghi",
		"X-User-Id":     "018f3c2a-0000-7000-8000-0000000000u9",
		"X-Device-Id":   "018f3c2a-0000-7000-8000-0000000000d9",
	})
	if rec.Code != http.StatusOK {
		t.Fatalf("me status = %d, body = %s", rec.Code, rec.Body)
	}
	md := user.md()
	if v := md.Get("authorization"); len(v) == 0 || v[0] != "Bearer abc.def.ghi" {
		t.Fatalf("authorization 未透传: %v", md)
	}
	if v := md.Get("x-user-id"); len(v) == 0 || v[0] != "018f3c2a-0000-7000-8000-0000000000u9" {
		t.Fatalf("x-user-id 未透传: %v", md)
	}
	if v := md.Get("x-device-id"); len(v) == 0 || v[0] != "018f3c2a-0000-7000-8000-0000000000d9" {
		t.Fatalf("x-device-id 未透传: %v", md)
	}
}

// ---------- 6. X-Protocol-Version 拒绝（SYNC_PROTOCOL.md §10） ----------

func TestProtocolVersion(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})
	body := []byte(`{"scope":"user_data","mutations":[{"mutation_id":"m","entity_type":"mistake","entity_id":"e","op":"delete","base_seq":0,"client_updated_at":"2026-10-09T08:30:00Z"}]}`)

	// 缺失 → 400
	rec := doReq(t, h, "POST", "/sync/push", body, map[string]string{"X-Device-Id": "d"})
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("缺协议版本应 400, got %d", rec.Code)
	}
	var eb struct {
		Code string `json:"code"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &eb)
	if eb.Code != "UNSUPPORTED_PROTOCOL_VERSION" {
		t.Fatalf("code = %q", eb.Code)
	}

	// 非 1 → 400
	rec = doReq(t, h, "POST", "/sync/push", body, map[string]string{"X-Protocol-Version": "2", "X-Device-Id": "d"})
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("协议版本 2 应 400, got %d", rec.Code)
	}

	// 1 → 放行
	rec = doReq(t, h, "POST", "/sync/push", body, syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("协议版本 1 应放行, got %d body %s", rec.Code, rec.Body)
	}

	// 非 sync 端点不强制（/users/me 无该头也正常）
	rec = doReq(t, h, "GET", "/users/me", nil, nil)
	if rec.Code != http.StatusOK {
		t.Fatalf("非 sync 端点不应强制协议版本, got %d", rec.Code)
	}
}

func TestKnowledgeCurriculaEndpoints(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{version: 12})

	rec := doReq(t, h, "GET", "/knowledge/curricula?subject_id=1", nil, syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("curricula status = %d, body = %s", rec.Code, rec.Body)
	}
	var list struct {
		Curricula  []map[string]any `json:"curricula"`
		Selections []map[string]any `json:"selections"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &list); err != nil {
		t.Fatal(err)
	}
	if len(list.Curricula) != 1 || list.Curricula[0]["code"] != "junior-rjb" || list.Curricula[0]["subject_id"] != float64(1) {
		t.Fatalf("curricula 不符: %s", rec.Body)
	}
	if len(list.Selections) != 1 || list.Selections[0]["curriculum_id"] != float64(3) {
		t.Fatalf("selections 不符: %s", rec.Body)
	}

	rec = doReq(t, h, "PUT", "/knowledge/curricula/selection", []byte(`{"subject_id":1,"curriculum_id":4}`), syncHeaders)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"curriculum_id":4`) {
		t.Fatalf("set selection = %d %s", rec.Code, rec.Body)
	}
	rec = doReq(t, h, "PUT", "/knowledge/curricula/selection", []byte(`{"curriculum_id":4}`), syncHeaders)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("缺 subject_id 应 400, got %d", rec.Code)
	}

	rec = doReq(t, h, "GET", "/knowledge/points/101/mappings", nil, syncHeaders)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"relation":"EQUIVALENT"`) ||
		!strings.Contains(rec.Body.String(), `"curriculum_id":4`) {
		t.Fatalf("mappings = %d %s", rec.Code, rec.Body)
	}

	rec = doReq(t, h, "GET", "/knowledge/tree?subject_id=1&curriculum_id=-1", nil, syncHeaders)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"curriculum_id":-1`) {
		t.Fatalf("tree = %d %s", rec.Code, rec.Body)
	}
}
