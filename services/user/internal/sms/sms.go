// Package sms 抽象短信验证码下发渠道：AUTH_DEV_MODE=true 时用 LogSender 打日志
// （验证码掩码）；配置 SMS_WEBHOOK_URL 时启用 WebhookSender（对接供应商网关的
// webhook 转发层）。两者都未配置时 FromEnv 返回 error，由调用方启动 fail-fast。
package sms

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"time"
)

// Sender 下发一条短信验证码。
type Sender interface {
	Send(ctx context.Context, phone, code string) error
}

// RetryableError 可重试错误（429/5xx/网络与超时），调用方据此决定是否提示稍后重试。
type RetryableError struct{ Err error }

func (e *RetryableError) Error() string { return e.Err.Error() }
func (e *RetryableError) Unwrap() error { return e.Err }

// FromEnv 按环境选择实现：SMS_WEBHOOK_URL 配置时用 WebhookSender；
// 否则仅在显式开发模式（AUTH_DEV_MODE=true）下回退 LogSender。
// 两者皆不满足时返回 error（调用方应启动 fail-fast）——生产环境不得把验证码打进日志。
func FromEnv() (Sender, error) {
	if url := os.Getenv("SMS_WEBHOOK_URL"); url != "" {
		return NewWebhookSender(url), nil
	}
	if os.Getenv("AUTH_DEV_MODE") == "true" {
		return NewLogSender(), nil
	}
	return nil, errors.New("sms: 未配置 SMS_WEBHOOK_URL 且 AUTH_DEV_MODE != true，无安全的验证码下发渠道")
}

// ---- LogSender（AUTH_DEV_MODE=true 的本地开发） ----

// LogSender 仅打日志（手机号脱敏、验证码掩码），不下发真实短信。
// 联调取码应走 DB 读未消费码（见 scripts/devstack.sh e2e），不依赖日志明文。
type LogSender struct{}

func NewLogSender() *LogSender { return &LogSender{} }

func (l *LogSender) Send(_ context.Context, phone, code string) error {
	log.Printf("sms code for %s: %s (log sender)", maskPhone(phone), maskCode(code))
	return nil
}

// ---- WebhookSender（SMS_WEBHOOK_URL 启用） ----

// WebhookSender POST JSON {"phone": ..., "code": ...} 到配置的 webhook 地址。
// 4xx 为不可重试错误；429/5xx/网络与超时返回 *RetryableError。
type WebhookSender struct {
	url  string
	http *http.Client
}

func NewWebhookSender(url string) *WebhookSender {
	return &WebhookSender{url: url, http: &http.Client{Timeout: 10 * time.Second}}
}

type webhookRequest struct {
	Phone string `json:"phone"`
	Code  string `json:"code"`
}

func (w *WebhookSender) Send(ctx context.Context, phone, code string) error {
	raw, err := json.Marshal(webhookRequest{Phone: phone, Code: code})
	if err != nil {
		return fmt.Errorf("sms: marshal request: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, w.url, bytes.NewReader(raw))
	if err != nil {
		return fmt.Errorf("sms: new request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")

	resp, err := w.http.Do(req)
	if err != nil {
		return &RetryableError{Err: err}
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return &RetryableError{Err: err}
	}
	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500 {
		return &RetryableError{Err: fmt.Errorf("sms webhook status %d: %s", resp.StatusCode, truncate(body, 256))}
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("sms webhook status %d: %s", resp.StatusCode, truncate(body, 256))
	}
	return nil
}

// maskPhone 手机号脱敏：138****1234。
func maskPhone(phone string) string {
	if len(phone) != 11 {
		return phone
	}
	return phone[:3] + "****" + phone[7:]
}

// maskCode 验证码掩码：仅保留首尾各 1 位（123456 → 1****6），防止明文进日志。
func maskCode(code string) string {
	if len(code) < 2 {
		return "****"
	}
	return code[:1] + "****" + code[len(code)-1:]
}

func truncate(b []byte, n int) string {
	if len(b) > n {
		return string(b[:n])
	}
	return string(b)
}
