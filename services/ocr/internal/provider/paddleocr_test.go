package provider_test

// PaddleOCR sidecar provider 单测：httptest 假拉图源 + 假 sidecar，
// 验证取图→b64 请求形态与响应/错误分类（契约同时锁定 sidecar 的 wire 格式）。

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/phantommatthew/mathematics/services/ocr/internal/provider"
)

// fakeImage 假图片字节（内容无须合法，provider 只做透传）。
var fakeImage = []byte("FAKE-PNG-BYTES")

// newPaddleOCR 起假 sidecar 并把 provider 指向它；OBJECT_STORAGE 显式置空，
// 避免受宿主机环境影响（s3 模式下 provider 会把非 URL 引用当 object_key）。
func newPaddleOCR(t *testing.T, handler http.HandlerFunc) *provider.PaddleOCRProvider {
	t.Helper()
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	t.Setenv("PADDLEOCR_ENDPOINT", srv.URL+"/ocr")
	t.Setenv("OBJECT_STORAGE", "")
	return provider.NewPaddleOCRProvider()
}

// imageServer 起假拉图源，返回图片字节。
func imageServer(t *testing.T) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(fakeImage)
	}))
	t.Cleanup(srv.Close)
	return srv
}

func TestPaddleOCRRecognizeSuccess(t *testing.T) {
	var gotBody map[string]any
	p := newPaddleOCR(t, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/ocr" {
			t.Errorf("path 错误: %s", r.URL.Path)
		}
		raw, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(raw, &gotBody)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"text":"求 f(x) 的零点","latex":"f(x)=x^{2}-2x-3"}`))
	})

	res, err := p.Recognize(t.Context(), imageServer(t).URL+"/img/q.png")
	if err != nil {
		t.Fatalf("Recognize: %v", err)
	}
	// 字段映射：text/latex 直通 Result（kp 推荐由 worker 打标，不经 provider）
	if res.Text != "求 f(x) 的零点" || res.Latex != "f(x)=x^{2}-2x-3" {
		t.Fatalf("结果错误: %+v", res)
	}
	// 请求形态：Go 侧拉图后统一 image_b64，不传 image_url
	if gotBody["image_b64"] != base64.StdEncoding.EncodeToString(fakeImage) {
		t.Fatalf("image_b64 错误: %v", gotBody["image_b64"])
	}
	if _, ok := gotBody["image_url"]; ok {
		t.Fatalf("不应传 image_url: %v", gotBody)
	}
}

func TestPaddleOCRRecognize429Retryable(t *testing.T) {
	p := newPaddleOCR(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusTooManyRequests)
		_, _ = w.Write([]byte(`{"error":"rate limited"}`))
	})

	_, err := p.Recognize(t.Context(), imageServer(t).URL+"/img/q.png")
	var retryable *provider.RetryableError
	if err == nil || !errors.As(err, &retryable) {
		t.Fatalf("429 应可重试: %v", err)
	}
}

func TestPaddleOCRRecognize5xxRetryable(t *testing.T) {
	p := newPaddleOCR(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
		_, _ = w.Write([]byte(`{"error":"pipeline crashed"}`))
	})

	_, err := p.Recognize(t.Context(), imageServer(t).URL+"/img/q.png")
	var retryable *provider.RetryableError
	if err == nil || !errors.As(err, &retryable) {
		t.Fatalf("500 应可重试: %v", err)
	}
}

func TestPaddleOCRRecognize400NotRetryable(t *testing.T) {
	p := newPaddleOCR(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusBadRequest)
		_, _ = w.Write([]byte(`{"error":"image_b64 非法"}`))
	})

	_, err := p.Recognize(t.Context(), imageServer(t).URL+"/img/q.png")
	if err == nil {
		t.Fatal("应返回错误")
	}
	var retryable *provider.RetryableError
	if errors.As(err, &retryable) {
		t.Fatalf("400 不应可重试: %v", err)
	}
}

func TestPaddleOCRRecognizeBusinessError(t *testing.T) {
	// 200 但带 error 字段（sidecar 业务错误约定）：不可重试
	p := newPaddleOCR(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"error":"无法解析的版面"}`))
	})

	_, err := p.Recognize(t.Context(), imageServer(t).URL+"/img/q.png")
	if err == nil {
		t.Fatal("应返回错误")
	}
	var retryable *provider.RetryableError
	if errors.As(err, &retryable) {
		t.Fatalf("业务 error 不应可重试: %v", err)
	}
}

func TestPaddleOCRRecognizeTimeout(t *testing.T) {
	// sidecar 慢于客户端 ctx：超时 → 网络/超时类可重试。
	// handler 用固定短 sleep 而非等待断连——httptest.Server.Close 会等 handler 返回。
	p := newPaddleOCR(t, func(w http.ResponseWriter, _ *http.Request) {
		time.Sleep(300 * time.Millisecond)
		_, _ = w.Write([]byte(`{"text":"迟到的结果","latex":""}`))
	})

	ctx, cancel := context.WithTimeout(t.Context(), 50*time.Millisecond)
	defer cancel()
	_, err := p.Recognize(ctx, imageServer(t).URL+"/img/q.png")
	var retryable *provider.RetryableError
	if err == nil || !errors.As(err, &retryable) {
		t.Fatalf("超时应可重试: %v", err)
	}
}

func TestPaddleOCRObjectKeyWithoutS3(t *testing.T) {
	// 真实链路里 image_url 是 object_key（见 paddleocr.go 类型注释）；
	// 未配 OBJECT_STORAGE=s3 时应报不可重试的配置错误而非空转重试
	p := newPaddleOCR(t, func(w http.ResponseWriter, _ *http.Request) {
		t.Error("不应触达 sidecar")
	})

	_, err := p.Recognize(t.Context(), "user-1/2026-10/abc.jpg")
	if err == nil {
		t.Fatal("应返回错误")
	}
	var retryable *provider.RetryableError
	if errors.As(err, &retryable) {
		t.Fatalf("object_key 无 s3 配置不应可重试: %v", err)
	}
}

// 共享令牌：OCR_SIDECAR_TOKEN 配置后请求必须带 X-OCR-Sidecar-Token 头；
// 未配置时不带（同机回环调试路径，sidecar 侧同样空 token 不鉴权）。
func TestPaddleOCRSidecarTokenHeader(t *testing.T) {
	var gotToken string
	p := newPaddleOCR(t, func(w http.ResponseWriter, r *http.Request) {
		gotToken = r.Header.Get("X-OCR-Sidecar-Token")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"text":"t","latex":""}`))
	})
	t.Setenv("OCR_SIDECAR_TOKEN", "test-sidecar-token")
	p2 := provider.NewPaddleOCRProvider()
	_ = p // 上面的 p 无 token（env 在构造后设置），用 p2 验证带头
	if _, err := p2.Recognize(t.Context(), imageServer(t).URL+"/img/q.png"); err != nil {
		t.Fatal(err)
	}
	if gotToken != "test-sidecar-token" {
		t.Fatalf("sidecar token 头 = %q, want test-sidecar-token", gotToken)
	}
}
