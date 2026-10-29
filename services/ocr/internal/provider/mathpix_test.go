package provider_test

// Mathpix 真实 HTTP 实现单测：httptest 假服务器验证请求形态与响应/错误分类。

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/phantommatthew/mathematics/services/ocr/internal/provider"
)

// newMathpix 起一个假 Mathpix 服务器并把 provider 指向它。
func newMathpix(t *testing.T, handler http.HandlerFunc) *provider.MathpixProvider {
	t.Helper()
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	t.Setenv("MATHPIX_ENDPOINT", srv.URL)
	t.Setenv("MATHPIX_APP_ID", "test-app-id")
	t.Setenv("MATHPIX_APP_KEY", "test-app-key")
	return provider.NewMathpixProvider()
}

func TestMathpixRecognizeSuccess(t *testing.T) {
	var gotBody map[string]any
	var gotAppID, gotAppKey string
	p := newMathpix(t, func(w http.ResponseWriter, r *http.Request) {
		gotAppID, gotAppKey = r.Header.Get("app_id"), r.Header.Get("app_key")
		raw, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(raw, &gotBody)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"text":"求 f(x) 的零点","latex_styled":"f(x)=x^{2}-2x-3"}`))
	})

	res, err := p.Recognize(t.Context(), "https://img.example.com/q.png")
	if err != nil {
		t.Fatalf("Recognize: %v", err)
	}
	if res.Text != "求 f(x) 的零点" || res.Latex != "f(x)=x^{2}-2x-3" {
		t.Fatalf("结果错误: %+v", res)
	}
	// 请求形态：headers app_id/app_key，body src + formats
	if gotAppID != "test-app-id" || gotAppKey != "test-app-key" {
		t.Fatalf("auth headers 错误: app_id=%q app_key=%q", gotAppID, gotAppKey)
	}
	if gotBody["src"] != "https://img.example.com/q.png" {
		t.Fatalf("src 错误: %v", gotBody["src"])
	}
	formats, ok := gotBody["formats"].([]any)
	if !ok || len(formats) != 2 || formats[0] != "text" || formats[1] != "latex_styled" {
		t.Fatalf("formats 错误: %v", gotBody["formats"])
	}
}

func TestMathpixRecognize4xxNotRetryable(t *testing.T) {
	p := newMathpix(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusBadRequest)
		_, _ = w.Write([]byte(`{"error_info":{"id":"image_download_error","message":"cannot fetch src"}}`))
	})

	_, err := p.Recognize(t.Context(), "https://img.example.com/bad.png")
	if err == nil {
		t.Fatal("应返回错误")
	}
	var retryable *provider.RetryableError
	if errors.As(err, &retryable) {
		t.Fatalf("4xx 不应可重试: %v", err)
	}
}

func TestMathpixRecognize429Retryable(t *testing.T) {
	p := newMathpix(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusTooManyRequests)
		_, _ = w.Write([]byte(`{"error":"rate limit exceeded"}`))
	})

	_, err := p.Recognize(t.Context(), "https://img.example.com/q.png")
	if err == nil {
		t.Fatal("应返回错误")
	}
	var retryable *provider.RetryableError
	if !errors.As(err, &retryable) {
		t.Fatalf("429 应可重试: %v", err)
	}
}
