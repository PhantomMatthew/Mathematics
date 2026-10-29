package server_test

// 网关验签安全测试（非 dev 模式，AUTH_DEV_MODE 关闭形态）：
// uploads 端点必须验签；伪造 X-User-Id 被剥离/拒绝；伪造自签 JWT 过不了；
// 合法 token 放行且身份取验签后 sub。

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"google.golang.org/grpc"

	"github.com/google/uuid"

	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/gateway/internal/server"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

const gwTestSecret = "gw-test-secret-0123456789abcdef0123" // ≥32 字节

// newSecureGateway 非 dev 模式网关（验签开启、X-User-Id 剥离）。
func newSecureGateway(t *testing.T, user *fakeUserSvc) http.Handler {
	t.Helper()
	up := upstream.NewFromConns(
		dialBufconn(t, func(gs *grpc.Server) { userv1.RegisterUserServiceServer(gs, user) }),
		dialBufconn(t, func(gs *grpc.Server) { mistakev1.RegisterMistakeServiceServer(gs, &fakeMistakeSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { reviewv1.RegisterReviewServiceServer(gs, &fakeReviewSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { practicev1.RegisterPracticeServiceServer(gs, &fakePracticeSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { knowledgev1.RegisterKnowledgeServiceServer(gs, &fakeKnowledgeSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { statsv1.RegisterStatsServiceServer(gs, &fakeStatsSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { exportv1.RegisterExportServiceServer(gs, &fakeExportSvc{}) }),
	)
	store := &uploads.Store{Dir: t.TempDir(), PublicBase: "http://localhost:9080"}
	return server.New(up, store,
		server.WithAuth(auth.NewManager(gwTestSecret, "mistake-app"), false)).Handler()
}

func issueToken(t *testing.T, secret string, uid uuid.UUID) string {
	t.Helper()
	tok, _, _, err := auth.NewManager(secret, "mistake-app").Issue(uid, uuid.New())
	if err != nil {
		t.Fatalf("issue: %v", err)
	}
	return tok
}

// 伪造 X-User-Id：uploads 拒绝（401），业务端点不透传给上游。
func TestForgedXUserIDRejected(t *testing.T) {
	user := &fakeUserSvc{}
	h := newSecureGateway(t, user)
	forged := uuid.NewString()

	// uploads STS：仅有伪造 X-User-Id → 401
	rec := doReq(t, h, "POST", "/uploads/sts",
		[]byte(`{"purpose":"avatar","file_ext":"png"}`), map[string]string{"X-User-Id": forged})
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("伪造 X-User-Id 应 401, got %d body %s", rec.Code, rec.Body)
	}

	// 业务端点：X-User-Id 不得透传到上游 metadata
	rec = doReq(t, h, "GET", "/users/me", nil, map[string]string{"X-User-Id": forged})
	if rec.Code != http.StatusOK {
		t.Fatalf("me status = %d, body = %s", rec.Code, rec.Body)
	}
	if v := user.md().Get("x-user-id"); len(v) != 0 {
		t.Fatalf("非 dev 模式 X-User-Id 应被剥离，不得透传: %v", v)
	}
}

// 伪造自签 JWT（错误密钥）过不了 uploads；合法 token 放行且 key 前缀 = 验签 sub。
func TestUploadsRequiresVerifiedJWT(t *testing.T) {
	h := newSecureGateway(t, &fakeUserSvc{})
	uid := uuid.New()

	// 自签 token（攻击者密钥）→ 401
	forged := issueToken(t, "attacker-controlled-secret-000000000", uid)
	rec := doReq(t, h, "POST", "/uploads/sts",
		[]byte(`{"purpose":"mistake_image","file_ext":"jpg"}`),
		map[string]string{"Authorization": "Bearer " + forged})
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("自签 token 应 401, got %d body %s", rec.Code, rec.Body)
	}

	// 合法 token → 200，object_key 首段 = 验签后 sub（不受伪造 X-User-Id 影响）
	tok := issueToken(t, gwTestSecret, uid)
	rec = doReq(t, h, "POST", "/uploads/sts",
		[]byte(`{"purpose":"mistake_image","file_ext":"jpg"}`),
		map[string]string{"Authorization": "Bearer " + tok, "X-User-Id": uuid.NewString()})
	if rec.Code != http.StatusOK {
		t.Fatalf("合法 token 应 200, got %d body %s", rec.Code, rec.Body)
	}
	var sts struct {
		ObjectKey string `json:"object_key"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &sts); err != nil {
		t.Fatalf("decode sts: %v", err)
	}
	if !strings.HasPrefix(sts.ObjectKey, uid.String()+"/") {
		t.Fatalf("object_key 首段应为验签 sub: %s", sts.ObjectKey)
	}

	// PUT/GET roundtrip 走验签身份；跨用户 key 403
	rec = doReq(t, h, "PUT", "/uploads/dev/"+sts.ObjectKey, []byte("img"),
		map[string]string{"Authorization": "Bearer " + tok})
	if rec.Code != http.StatusOK {
		t.Fatalf("put status = %d, body = %s", rec.Code, rec.Body)
	}
	rec = doReq(t, h, "GET", "/uploads/dev/"+sts.ObjectKey, nil,
		map[string]string{"Authorization": "Bearer " + tok})
	if rec.Code != http.StatusOK {
		t.Fatalf("get status = %d, body = %s", rec.Code, rec.Body)
	}
	otherKey := strings.Replace(sts.ObjectKey, uid.String(), uuid.NewString(), 1)
	rec = doReq(t, h, "GET", "/uploads/dev/"+otherKey, nil,
		map[string]string{"Authorization": "Bearer " + tok})
	if rec.Code != http.StatusForbidden {
		t.Fatalf("跨用户读应 403, got %d", rec.Code)
	}
}
