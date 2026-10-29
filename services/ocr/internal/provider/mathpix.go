package provider

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/phantommatthew/mathematics/pkg/storage"
)

// MathpixProvider Mathpix /v3/text 真实调用（公式识别，ARCHITECTURE.md §2）。
// 熔断已由 provider.Breaker 包装（cmd/main.go 接线）；调用计数近似可由 ocr_tasks.retry_count 推算，
// 精确计量落库待供应商计量表设计（与 llm_usage_logs 对齐的 provider_usage_logs，V2 再做）。
//
// imageURL 形态（与 PaddleOCRProvider 同一结论）：真实链路里 ocr_tasks.image_url 写的是
// STS 返回的 object_key 而非公网 URL。Mathpix 是 SaaS，必须给它一个其可拉取的 URL，
// 因此 object_key 先经 pkg/storage 生成预签名 GET URL 再作为 src 传入（离线 HMAC 签名，
// 无额外网络往返）。私有化/内网对象存储 Mathpix 拉不到，该场景应改用 paddleocr 通道。
type MathpixProvider struct {
	appID    string
	appKey   string
	endpoint string
	http     *http.Client
	s3       *storage.S3 // object_key → 预签名 GET URL（OBJECT_STORAGE=s3 时非 nil）
	s3Err    error       // OBJECT_STORAGE=s3 但参数缺失的配置错误
}

// RetryableError 可重试错误（429/5xx/网络与超时），调用方据此决定是否回队重试。
type RetryableError struct{ Err error }

func (e *RetryableError) Error() string { return e.Err.Error() }
func (e *RetryableError) Unwrap() error { return e.Err }

func NewMathpixProvider() *MathpixProvider {
	endpoint := os.Getenv("MATHPIX_ENDPOINT")
	if endpoint == "" {
		endpoint = "https://api.mathpix.com/v3/text"
	}
	s3c, s3err := storage.FromEnv()
	return &MathpixProvider{
		appID:    os.Getenv("MATHPIX_APP_ID"),
		appKey:   os.Getenv("MATHPIX_APP_KEY"),
		endpoint: endpoint,
		http:     &http.Client{Timeout: 30 * time.Second},
		s3:       s3c,
		s3Err:    s3err,
	}
}

func (m *MathpixProvider) Name() string { return "mathpix" }

// presignTTL 预签名 GET URL 有效期：Mathpix 收到请求后随即拉图，5 分钟足够。
const presignTTL = 5 * time.Minute

// StorageReady 启动期 fail-fast 校验（cmd/main.go 调用）：真实链路 image_url 恒为
// object_key，拿不到存储句柄时所有任务都会不可重试失败，不如启动即暴露配置错误。
func (m *MathpixProvider) StorageReady() error {
	if m.s3 != nil {
		return nil
	}
	if m.s3Err != nil {
		return fmt.Errorf("对象存储配置错误: %w", m.s3Err)
	}
	return errors.New("image_url 实为 object_key，Mathpix 需经预签名 URL 拉图：请为 ocr-svc 配置 OBJECT_STORAGE=s3 与 S3_*（私有化内网存储请改用 OCR_PROVIDER=paddleocr）")
}

// ---- Mathpix /v3/text wire 格式 ----

type mathpixRequest struct {
	Src     string   `json:"src"`
	Formats []string `json:"formats"`
}

type mathpixResponse struct {
	Text        string `json:"text"`
	LatexStyled string `json:"latex_styled"`
	Error       string `json:"error"`
	ErrorInfo   struct {
		ID      string `json:"id"`
		Message string `json:"message"`
	} `json:"error_info"`
}

// Recognize 调 Mathpix 识别一张题目图片，返回纯文本 + LaTeX。
// imageURL 为 http(s):// 时直接作为 src；否则按 object_key 生成预签名 GET URL
// （预签名失败为配置/凭证问题，属不可重试错误）。
// 4xx 与业务 error 为不可重试错误；429/5xx/网络与超时返回 *RetryableError。
// suggested_kp_ids 不由 Mathpix 产出：worker 在识别成功后调 llm-gateway
// TAG_KP 打标（internal/clients/llm.go），组合进回写与事件。
func (m *MathpixProvider) Recognize(ctx context.Context, imageURL string) (*Result, error) {
	if m.appID == "" || m.appKey == "" {
		return nil, errors.New("mathpix: MATHPIX_APP_ID / MATHPIX_APP_KEY 未配置")
	}

	src := imageURL
	if !strings.HasPrefix(imageURL, "http://") && !strings.HasPrefix(imageURL, "https://") {
		if m.s3 == nil {
			if m.s3Err != nil {
				return nil, fmt.Errorf("mathpix: 对象存储配置错误: %w", m.s3Err)
			}
			return nil, fmt.Errorf("mathpix: image_url=%q 是 object_key 而非 URL，需配置 OBJECT_STORAGE=s3 与 S3_* 生成预签名 URL", imageURL)
		}
		u, err := m.s3.PresignGet(ctx, imageURL, presignTTL)
		if err != nil {
			return nil, fmt.Errorf("mathpix: 预签名 GET %s: %w", imageURL, err)
		}
		src = u
	}

	raw, err := json.Marshal(mathpixRequest{Src: src, Formats: []string{"text", "latex_styled"}})
	if err != nil {
		return nil, fmt.Errorf("mathpix: marshal request: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, m.endpoint, bytes.NewReader(raw))
	if err != nil {
		return nil, fmt.Errorf("mathpix: new request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("app_id", m.appID)
	req.Header.Set("app_key", m.appKey)

	resp, err := m.http.Do(req)
	if err != nil {
		return nil, &RetryableError{Err: err}
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, &RetryableError{Err: err}
	}

	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500 {
		return nil, &RetryableError{Err: fmt.Errorf("mathpix status %d: %s", resp.StatusCode, truncate(body, 256))}
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("mathpix status %d: %s", resp.StatusCode, truncate(body, 256))
	}

	var parsed mathpixResponse
	if err := json.Unmarshal(body, &parsed); err != nil {
		return nil, fmt.Errorf("mathpix: decode response: %w", err)
	}
	if parsed.Error != "" || parsed.ErrorInfo.ID != "" {
		msg := parsed.Error
		if parsed.ErrorInfo.Message != "" {
			msg = parsed.ErrorInfo.Message
		}
		return nil, fmt.Errorf("mathpix error: %s", msg)
	}

	return &Result{Text: parsed.Text, Latex: parsed.LatexStyled}, nil
}

func truncate(b []byte, n int) string {
	if len(b) > n {
		return string(b[:n])
	}
	return string(b)
}
