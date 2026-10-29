package provider

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/phantommatthew/mathematics/pkg/storage"
)

// PaddleOCRProvider 自托管 PaddleOCR sidecar（services/ocr/sidecar）的客户端，
// Mathpix 的开源替代通道，同时服务 toB 私有化场景（数据不出内网，无第三方凭证）。
//
// imageURL 形态调查结论（决定本 provider 的取图职责）：
// ocr_tasks.image_url 名字虽叫 url，真实链路里客户端写入 content.images 的是 STS
// 返回的 object_key（如 user-1/2026-10/abc.jpg，local 与 s3 模式同），mistake-svc
// 原样转发进事件与任务表。因此本 provider 自己负责把引用解析成图片字节：
//   - http(s):// 开头：直接 GET（兼容外部 URL / 预签名 GET）；
//   - 其余按 object_key 处理：经 pkg/storage s3.Get 取图，要求 ocr-svc 配置
//     OBJECT_STORAGE=s3 + S3_*；local 模式图片在网关本地盘，ocr-svc 不可达，报不可重试错误。
//
// 取到字节后统一 base64 进 image_b64 传给 sidecar，而不是把 URL 丢给 sidecar 拉图：
// sidecar 保持无凭证、无存储依赖（私有化部署时对象存储凭证不出 Go 服务边界），契约单一；
// 代价是图片字节在 Go→sidecar 间多搬运一次（同机/内网，网关侧本就有 10MB 上限，可接受）。
// sidecar 曾有 image_url 直通入口，因 SSRF 风险已删除（server.py 头部注释），
// image_b64 是唯一入口。
//
// 熔断已由 provider.Breaker 包装（cmd/main.go 接线），错误语义与 Mathpix 一致：
// 429/5xx/网络与超时 → *RetryableError；4xx 与业务 error 字段 → 不可重试。
type PaddleOCRProvider struct {
	endpoint string
	token    string       // OCR_SIDECAR_TOKEN：sidecar 共享令牌（非空时随请求头发送）
	http     *http.Client // sidecar 调用：60s（CPU 推理慢）
	fetch    *http.Client // http(s) 拉图
	s3       *storage.S3  // object_key 取图（OBJECT_STORAGE=s3 时非 nil）
	s3Err    error        // OBJECT_STORAGE=s3 但参数缺失的配置错误，Recognize 时报出
}

// maxImageBytes 与网关上传上限一致（10MB），防御异常响应撑爆内存。
const maxImageBytes = 10 << 20

func NewPaddleOCRProvider() *PaddleOCRProvider {
	endpoint := os.Getenv("PADDLEOCR_ENDPOINT")
	if endpoint == "" {
		endpoint = "http://localhost:8900/ocr"
	}
	s3c, s3err := storage.FromEnv()
	token := os.Getenv("OCR_SIDECAR_TOKEN")
	if token == "" {
		log.Printf("paddleocr: OCR_SIDECAR_TOKEN 未配置——sidecar 无鉴权，仅限同机回环；跨主机/容器部署必须配置并与 sidecar 侧一致")
	}
	return &PaddleOCRProvider{
		endpoint: endpoint,
		token:    token,
		http:     &http.Client{Timeout: 60 * time.Second},
		fetch:    &http.Client{Timeout: 30 * time.Second},
		s3:       s3c,
		s3Err:    s3err,
	}
}

func (p *PaddleOCRProvider) Name() string { return "paddleocr" }

// ---- sidecar 内部契约（services/ocr/sidecar/server.py，Go 侧只用 image_b64）----

type paddleRequest struct {
	ImageB64 string `json:"image_b64"`
}

type paddleResponse struct {
	Text  string `json:"text"`
	Latex string `json:"latex"`
	Error string `json:"error"`
}

// Recognize 取图 → 调 sidecar 识别，返回纯文本 + LaTeX。
// 取图失败分类：http 源 429/5xx、对象存储非 NotFound 错误、网络/超时 → 可重试；
// http 源 4xx、对象不存在、object_key 但无 s3 配置 → 不可重试。
func (p *PaddleOCRProvider) Recognize(ctx context.Context, imageURL string) (*Result, error) {
	img, err := p.fetchImage(ctx, imageURL)
	if err != nil {
		return nil, err
	}

	raw, err := json.Marshal(paddleRequest{ImageB64: base64.StdEncoding.EncodeToString(img)})
	if err != nil {
		return nil, fmt.Errorf("paddleocr: marshal request: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, p.endpoint, bytes.NewReader(raw))
	if err != nil {
		return nil, fmt.Errorf("paddleocr: new request: %w", err)
	}
	req.Header.Set("Content-Type", "application/json")
	if p.token != "" {
		req.Header.Set("X-OCR-Sidecar-Token", p.token)
	}

	resp, err := p.http.Do(req)
	if err != nil {
		return nil, &RetryableError{Err: err}
	}
	defer resp.Body.Close()

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, &RetryableError{Err: err}
	}

	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500 {
		return nil, &RetryableError{Err: fmt.Errorf("paddleocr status %d: %s", resp.StatusCode, truncate(body, 256))}
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("paddleocr status %d: %s", resp.StatusCode, truncate(body, 256))
	}

	var parsed paddleResponse
	if err := json.Unmarshal(body, &parsed); err != nil {
		return nil, fmt.Errorf("paddleocr: decode response: %w", err)
	}
	if parsed.Error != "" {
		return nil, fmt.Errorf("paddleocr error: %s", parsed.Error)
	}

	return &Result{Text: parsed.Text, Latex: parsed.Latex}, nil
}

// fetchImage 把任务表里的图片引用解析成字节（形态结论见类型注释）。
func (p *PaddleOCRProvider) fetchImage(ctx context.Context, ref string) ([]byte, error) {
	if strings.HasPrefix(ref, "http://") || strings.HasPrefix(ref, "https://") {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, ref, nil)
		if err != nil {
			return nil, fmt.Errorf("paddleocr: 非法图片 URL %q: %w", ref, err)
		}
		resp, err := p.fetch.Do(req)
		if err != nil {
			return nil, &RetryableError{Err: err}
		}
		defer resp.Body.Close()
		if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500 {
			return nil, &RetryableError{Err: fmt.Errorf("paddleocr: 拉图 %q status %d", ref, resp.StatusCode)}
		}
		if resp.StatusCode != http.StatusOK {
			return nil, fmt.Errorf("paddleocr: 拉图 %q status %d", ref, resp.StatusCode)
		}
		return io.ReadAll(io.LimitReader(resp.Body, maxImageBytes))
	}

	// object_key：走对象存储
	if p.s3 == nil {
		if p.s3Err != nil {
			return nil, fmt.Errorf("paddleocr: 对象存储配置错误: %w", p.s3Err)
		}
		return nil, fmt.Errorf("paddleocr: image_url=%q 是 object_key 而非 URL，需为 ocr-svc 配置 OBJECT_STORAGE=s3 与 S3_*（local 模式图片在网关本地盘，ocr-svc 不可达）", ref)
	}
	rc, _, _, err := p.s3.Get(ctx, ref)
	if err != nil {
		if storage.IsNotFound(err) {
			return nil, fmt.Errorf("paddleocr: 对象不存在 %s: %w", ref, err)
		}
		return nil, &RetryableError{Err: err}
	}
	defer rc.Close()
	return io.ReadAll(io.LimitReader(rc, maxImageBytes))
}
