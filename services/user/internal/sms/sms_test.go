package sms_test

// WebhookSender 单测：httptest 假服务器验证请求形态与错误分类（成功/4xx/429）；
// FromEnv 渠道选择（webhook / AUTH_DEV_MODE / fail-fast）与 LogSender 验证码掩码。

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/phantommatthew/mathematics/services/user/internal/sms"
)

func TestWebhookSenderSuccess(t *testing.T) {
	var got struct {
		Phone string `json:"phone"`
		Code  string `json:"code"`
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			t.Errorf("method = %s, want POST", r.Method)
		}
		if ct := r.Header.Get("Content-Type"); ct != "application/json" {
			t.Errorf("Content-Type = %s, want application/json", ct)
		}
		raw, _ := io.ReadAll(r.Body)
		if err := json.Unmarshal(raw, &got); err != nil {
			t.Errorf("decode body: %v", err)
		}
		w.WriteHeader(http.StatusOK)
	}))
	defer srv.Close()

	s := sms.NewWebhookSender(srv.URL)
	if err := s.Send(t.Context(), "13812341234", "123456"); err != nil {
		t.Fatalf("Send: %v", err)
	}
	if got.Phone != "13812341234" || got.Code != "123456" {
		t.Fatalf("webhook body 错误: %+v", got)
	}
}

func TestWebhookSender4xxNotRetryable(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusBadRequest)
		_, _ = w.Write([]byte(`{"error":"invalid phone"}`))
	}))
	defer srv.Close()

	s := sms.NewWebhookSender(srv.URL)
	err := s.Send(t.Context(), "13812341234", "123456")
	if err == nil {
		t.Fatal("应返回错误")
	}
	var retryable *sms.RetryableError
	if errors.As(err, &retryable) {
		t.Fatalf("4xx 不应可重试: %v", err)
	}
}

func TestWebhookSender429Retryable(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusTooManyRequests)
		_, _ = w.Write([]byte(`{"error":"rate limited"}`))
	}))
	defer srv.Close()

	s := sms.NewWebhookSender(srv.URL)
	err := s.Send(t.Context(), "13812341234", "123456")
	if err == nil {
		t.Fatal("应返回错误")
	}
	var retryable *sms.RetryableError
	if !errors.As(err, &retryable) {
		t.Fatalf("429 应可重试: %v", err)
	}
}

func TestFromEnvSelectsImplementation(t *testing.T) {
	t.Setenv("SMS_WEBHOOK_URL", "")
	t.Setenv("AUTH_DEV_MODE", "")
	if _, err := sms.FromEnv(); err == nil {
		t.Fatal("非 dev 模式且未配置 SMS_WEBHOOK_URL 应返回 error（启动 fail-fast）")
	}

	t.Setenv("AUTH_DEV_MODE", "true")
	s, err := sms.FromEnv()
	if err != nil {
		t.Fatalf("dev 模式应可用 LogSender: %v", err)
	}
	if _, ok := s.(*sms.LogSender); !ok {
		t.Fatal("AUTH_DEV_MODE=true 应返回 LogSender")
	}

	t.Setenv("SMS_WEBHOOK_URL", "http://127.0.0.1:9/hook")
	t.Setenv("AUTH_DEV_MODE", "")
	s, err = sms.FromEnv()
	if err != nil {
		t.Fatalf("配置 SMS_WEBHOOK_URL 不应报错: %v", err)
	}
	if _, ok := s.(*sms.WebhookSender); !ok {
		t.Fatal("配置 SMS_WEBHOOK_URL 应返回 WebhookSender")
	}
}

// LogSender 日志不得含验证码明文（H2）：手机号脱敏保留，验证码只留首尾各 1 位。
func TestLogSenderMasksCode(t *testing.T) {
	var buf bytes.Buffer
	old := log.Writer()
	log.SetOutput(&buf)
	defer log.SetOutput(old)

	if err := sms.NewLogSender().Send(t.Context(), "13812341234", "123456"); err != nil {
		t.Fatalf("Send: %v", err)
	}
	out := buf.String()
	if strings.Contains(out, "123456") {
		t.Fatalf("日志含验证码明文: %s", out)
	}
	if !strings.Contains(out, "1****6") {
		t.Fatalf("日志应含掩码验证码 1****6: %s", out)
	}
	if !strings.Contains(out, "138****1234") {
		t.Fatalf("手机号脱敏现状应保留: %s", out)
	}
}
