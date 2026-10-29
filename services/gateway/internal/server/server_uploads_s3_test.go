package server_test

// S3 模式 uploads 冒烟测试：bufconn fake 上游 + pkg/storage 假密钥实例，不连真实 S3。
// presign 纯离线 HMAC 签名；GET 代理用 httptest 伪 MinIO（HEAD stat + GET body）。

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc"

	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/gateway/internal/server"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// newS3Gateway 起 bufconn fakes + S3 模式网关 handler。
func newS3Gateway(t *testing.T, s3 *storage.S3) http.Handler {
	t.Helper()
	up := upstream.NewFromConns(
		dialBufconn(t, func(gs *grpc.Server) { userv1.RegisterUserServiceServer(gs, &fakeUserSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { mistakev1.RegisterMistakeServiceServer(gs, &fakeMistakeSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { reviewv1.RegisterReviewServiceServer(gs, &fakeReviewSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { practicev1.RegisterPracticeServiceServer(gs, &fakePracticeSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { knowledgev1.RegisterKnowledgeServiceServer(gs, &fakeKnowledgeSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { statsv1.RegisterStatsServiceServer(gs, &fakeStatsSvc{}) }),
		dialBufconn(t, func(gs *grpc.Server) { exportv1.RegisterExportServiceServer(gs, &fakeExportSvc{}) }),
	)
	store := &uploads.Store{Dir: t.TempDir(), PublicBase: "http://localhost:9080"}
	// 冒烟测试显式开 dev 模式（X-User-Id 假身份回退）
	return server.New(up, store, server.WithS3(s3), server.WithAuth(auth.NewManager("", "mistake-app"), true)).Handler()
}

func fakeS3(t *testing.T, endpoint string) *storage.S3 {
	t.Helper()
	s3, err := storage.New(endpoint, "test-ak", "test-sk", "mistakes-dev", false)
	if err != nil {
		t.Fatalf("storage.New: %v", err)
	}
	return s3
}

// S3 模式 STS：credential.url 为预签名 PUT（X-Amz-Signature），bucket 为真实桶名。
func TestUploadsS3STS(t *testing.T) {
	h := newS3Gateway(t, fakeS3(t, "localhost:59000"))
	uid := syncHeaders["X-User-Id"]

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
	if sts.Bucket != "mistakes-dev" {
		t.Fatalf("bucket = %q, want mistakes-dev", sts.Bucket)
	}
	if sts.Endpoint != "http://localhost:59000" {
		t.Fatalf("endpoint = %q", sts.Endpoint)
	}
	if sts.Credential.Method != "PUT" || !strings.HasPrefix(sts.ObjectKey, uid+"/") {
		t.Fatalf("sts 响应不符: %s", rec.Body)
	}
	// 预签名 URL：path-style 含 bucket/key，带 X-Amz-Signature 与 15min 过期
	wantPrefix := "http://localhost:59000/mistakes-dev/" + sts.ObjectKey
	if !strings.HasPrefix(sts.Credential.URL, wantPrefix) {
		t.Fatalf("credential.url 应指向 bucket/object: %s", sts.Credential.URL)
	}
	if !strings.Contains(sts.Credential.URL, "X-Amz-Signature=") ||
		!strings.Contains(sts.Credential.URL, "X-Amz-Expires=900") {
		t.Fatalf("credential.url 缺签名/过期参数: %s", sts.Credential.URL)
	}
}

// S3 模式 PUT dev 端点：409 提示直传预签名 URL（防误用）。
func TestUploadsS3PutConflict(t *testing.T) {
	h := newS3Gateway(t, fakeS3(t, "localhost:59000"))
	uid := syncHeaders["X-User-Id"]

	rec := doReq(t, h, "PUT", "/uploads/dev/"+uid+"/2026-10/x.jpg", []byte("fake"), syncHeaders)
	if rec.Code != http.StatusConflict {
		t.Fatalf("s3 模式 PUT dev 应 409, got %d body %s", rec.Code, rec.Body)
	}
	if !strings.Contains(rec.Body.String(), "预签名") {
		t.Fatalf("409 message 应指明预签名直传: %s", rec.Body)
	}
}

// S3 模式 GET dev 端点：网关代理，httptest 伪 MinIO 验证流式回写与隔离校验。
func TestUploadsS3GetProxy(t *testing.T) {
	uid := syncHeaders["X-User-Id"]
	key := uid + "/2026-10/x.jpg"
	content := "fake-jpeg-from-minio"

	// 伪 MinIO：HEAD = StatObject（元数据），GET = 取对象体；其他 key 返回 404（NoSuchKey）
	fake := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/mistakes-dev/"+key {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Type", "text/html") // 模拟被污染的对象元数据（直传可写任意类型）
		w.Header().Set("Last-Modified", time.Now().UTC().Format(http.TimeFormat))
		if r.Method == http.MethodHead {
			w.Header().Set("Content-Length", "20")
			return
		}
		_, _ = w.Write([]byte(content))
	}))
	defer fake.Close()

	h := newS3Gateway(t, fakeS3(t, strings.TrimPrefix(fake.URL, "http://")))

	rec := doReq(t, h, "GET", "/uploads/dev/"+key, nil, syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("get proxy status = %d, body = %s", rec.Code, rec.Body)
	}
	if rec.Body.String() != content {
		t.Fatalf("body = %q, want %q", rec.Body.String(), content)
	}
	// Content-Type 按 key 扩展名强制推导，不透传对象元数据（防 text/html 同源 XSS）
	if ct := rec.Header().Get("Content-Type"); ct != "image/jpeg" {
		t.Fatalf("Content-Type = %q, want image/jpeg（忽略对象元数据 text/html）", ct)
	}
	if v := rec.Header().Get("X-Content-Type-Options"); v != "nosniff" {
		t.Fatalf("X-Content-Type-Options = %q, want nosniff", v)
	}

	// 对象不存在 → 404
	rec = doReq(t, h, "GET", "/uploads/dev/"+uid+"/2026-10/missing.jpg", nil, syncHeaders)
	if rec.Code != http.StatusNotFound {
		t.Fatalf("missing object 应 404, got %d body %s", rec.Code, rec.Body)
	}

	// 跨用户 key → 403（首段隔离校验，不打到 S3）
	otherKey := strings.Replace(key, uid, "other-user", 1)
	rec = doReq(t, h, "GET", "/uploads/dev/"+otherKey, nil, syncHeaders)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("跨用户读应 403, got %d", rec.Code)
	}
}

// purpose=avatar：key = avatars/<uid>/<uuid>.<ext>，仅 jpg/png/webp，响应带 max_bytes=1MB。
func TestUploadsAvatarSTS(t *testing.T) {
	h := newS3Gateway(t, fakeS3(t, "localhost:59000"))
	uid := syncHeaders["X-User-Id"]

	rec := doReq(t, h, "POST", "/uploads/sts", []byte(`{"purpose":"avatar","file_ext":"webp"}`), syncHeaders)
	if rec.Code != http.StatusOK {
		t.Fatalf("avatar sts = %d, body %s", rec.Code, rec.Body)
	}
	var sts struct {
		ObjectKey   string `json:"object_key"`
		MaxBytes    int64  `json:"max_bytes"`
		ContentType string `json:"content_type"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &sts); err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(sts.ObjectKey, "avatars/"+uid+"/") || !strings.HasSuffix(sts.ObjectKey, ".webp") ||
		sts.MaxBytes != 1<<20 || sts.ContentType != "image/webp" {
		t.Fatalf("avatar sts 不符: %s", rec.Body)
	}
	for _, ext := range []string{"heic", "gif", "../x"} {
		rec = doReq(t, h, "POST", "/uploads/sts", []byte(`{"purpose":"avatar","file_ext":"`+ext+`"}`), syncHeaders)
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("avatar ext %s 应 400, got %d", ext, rec.Code)
		}
	}
}

// 本地盘 dev 模式：avatars/ 前缀隔离、1MB 上限、魔数校验。
func TestUploadsAvatarDevPut(t *testing.T) {
	h := newGateway(t, &fakeUserSvc{}, &fakeMistakeSvc{}, &fakeReviewSvc{}, &fakeKnowledgeSvc{})
	uid := syncHeaders["X-User-Id"]
	key := "avatars/" + uid + "/" + uuid.NewString() + ".png"
	png := append([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'}, make([]byte, 16)...)

	if rec := doReq(t, h, "PUT", "/uploads/dev/"+key, png, syncHeaders); rec.Code != http.StatusOK {
		t.Fatalf("avatar put = %d %s", rec.Code, rec.Body)
	}
	other := "avatars/" + uuid.NewString() + "/" + uuid.NewString() + ".png"
	if rec := doReq(t, h, "PUT", "/uploads/dev/"+other, png, syncHeaders); rec.Code != http.StatusForbidden {
		t.Fatalf("他人 avatars 前缀应 403, got %d", rec.Code)
	}
	if rec := doReq(t, h, "PUT", "/uploads/dev/"+key, make([]byte, 1<<20+1), syncHeaders); rec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf(">1MB 应 413, got %d", rec.Code)
	}
	if rec := doReq(t, h, "PUT", "/uploads/dev/"+key, []byte("<html>not an image"), syncHeaders); rec.Code != http.StatusBadRequest {
		t.Fatalf("非图片内容应 400, got %d", rec.Code)
	}
}
