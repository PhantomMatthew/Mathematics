package provider

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/phantommatthew/mathematics/pkg/storage"
)

const (
	defaultKimiVisionEndpoint       = "https://api.moonshot.cn/v1/chat/completions"
	defaultKimiVisionModel          = "k3.1-pro-highspeed"
	defaultKimiCodingVisionEndpoint = "https://api.kimi.com/coding/v1/chat/completions"
	defaultKimiCodingVisionModel    = "k3.1-pro-highspeed"
	defaultGLMVisionEndpoint        = "https://open.bigmodel.cn/api/paas/v4/chat/completions"
	defaultGLMVisionModel           = "glm-4.5v"
	visionResponseMaxTokens         = 8192
)

var errInvalidVisionImage = errors.New("无效图片")

const visionOCRPrompt = `你是错题 OCR 引擎。识别图片中的题目，保持原文和阅读顺序，不解题，不补充题目中不存在的内容。
只返回一个 JSON 对象：{"text":"全部题目的完整纯文本","latex":"全部题目的完整 LaTeX 文本","answer":"全部明确展示的答案","analysis":"全部明确展示的解析","mistake_marks":[],"question_count":1,"llm_incorrect":null,"incorrect_reason":"","questions":[{"text":"当前题的完整纯文本题干","latex":"当前题的完整题干，数学公式使用 $...$ LaTeX 表示","answer":"当前题明确展示的答案","analysis":"当前题明确展示的解析","mistake_marks":[],"llm_incorrect":null,"incorrect_reason":""}]}。
text 用于检索和知识点标注，保留文字、数字及公式的线性文本；latex 用于展示。顶层 text/latex 按阅读顺序包含全部题目，questions 按阅读顺序逐题拆分，question_count 必须等于 questions 数组长度。
一道题含多个小问仍作为一项；两道或以上独立印刷题目必须拆成不同项，不得把整页误判为单题。每项只包含当前题，不得重复包含其他题。
仅当图片明确印有答案或解析时提取到 answer/analysis，未展示时对应字段返回空字符串，不得自行解题或补写解析。
llm_incorrect 用于判断当前题的学生手写作答是否明确错误：可以通过验算判断正误，但不得把验算过程补写到 answer/analysis。作答正确返回 false；未作答、笔迹不清、题目信息不全或无法可靠判断时返回 null；只有能指出明确错误时返回 true，并在 incorrect_reason 用一句中文说明证据。不要把留空、未完成的题目判为错误，不要仅凭没有批改标记推断正误。顶层 llm_incorrect 在任一题明确错误时为 true，否则保持 null。
mistake_marks 只报告当前题旁边清晰可见的错题或错误批改痕迹，从 circle、cross、red_pen 中选择，可多个；没有或未确定时返回空数组，不得把其他题的标记归到当前题。顶层 mistake_marks 是全部题目标记的并集。
circle 表示圈出错题、错误答案或错误位置的手写圈画；cross 表示判错的手写叉号，不得把乘号、字母 x 或题目自身符号算作叉号；red_pen 表示红笔判错、扣分或错误批注，不包括装饰性红色印刷。
不要输出 Markdown 代码块、解释或其他字段。无法辨认的字符写为 [无法辨认]，不要猜测。`

// OpenAIVisionProvider 通过 OpenAI 兼容的多模态 chat/completions 接口识别题目图片。
type OpenAIVisionProvider struct {
	name            string
	endpoint        string
	apiKey          string
	model           string
	reasoningEffort string
	http            *http.Client
	fetch           *http.Client
	s3              *storage.S3
	s3Err           error
}

var _ OcrProvider = (*OpenAIVisionProvider)(nil)

// NewKimiVisionProvider 使用 Moonshot/Kimi 视觉模型。
func NewKimiVisionProvider() *OpenAIVisionProvider {
	apiKey := os.Getenv("MOONSHOT_API_KEY")
	if apiKey == "" {
		apiKey = os.Getenv("KIMI_API_KEY")
	}
	p := NewOpenAIVisionProvider(
		"kimi",
		visionEnv("KIMI_OCR_ENDPOINT", defaultKimiVisionEndpoint),
		apiKey,
		visionEnv("KIMI_OCR_MODEL", defaultKimiVisionModel),
	)
	p.reasoningEffort = "low"
	return p
}

// NewKimiCodingVisionProvider 使用 Kimi Coding Plan 的视觉模型和独立 API Key。
func NewKimiCodingVisionProvider() *OpenAIVisionProvider {
	p := NewOpenAIVisionProvider(
		"kimi-coding",
		visionEnv("KIMI_CODING_OCR_ENDPOINT", defaultKimiCodingVisionEndpoint),
		os.Getenv("KIMI_CODING_API_KEY"),
		visionEnv("KIMI_CODING_OCR_MODEL", defaultKimiCodingVisionModel),
	)
	p.reasoningEffort = "low"
	return p
}

// NewGLMVisionProvider 使用智谱 GLM 视觉模型。
func NewGLMVisionProvider() *OpenAIVisionProvider {
	apiKey := os.Getenv("GLM_API_KEY")
	if apiKey == "" {
		apiKey = os.Getenv("ZAI_API_KEY")
	}
	return NewOpenAIVisionProvider(
		"glm",
		visionEnv("GLM_OCR_ENDPOINT", defaultGLMVisionEndpoint),
		apiKey,
		visionEnv("GLM_OCR_MODEL", defaultGLMVisionModel),
	)
}

// NewOpenAIVisionProvider 构造 OpenAI 兼容视觉 OCR Provider。
func NewOpenAIVisionProvider(name, endpoint, apiKey, model string) *OpenAIVisionProvider {
	s3c, s3err := storage.FromEnv()
	return &OpenAIVisionProvider{
		name:     name,
		endpoint: endpoint,
		apiKey:   apiKey,
		model:    model,
		http:     &http.Client{Timeout: 120 * time.Second},
		fetch:    &http.Client{Timeout: 30 * time.Second},
		s3:       s3c,
		s3Err:    s3err,
	}
}

func (p *OpenAIVisionProvider) Name() string { return p.name }

type visionMessage struct {
	Role    string       `json:"role"`
	Content []visionPart `json:"content"`
}

type visionPart struct {
	Type     string          `json:"type"`
	Text     string          `json:"text,omitempty"`
	ImageURL *visionImageURL `json:"image_url,omitempty"`
}

type visionImageURL struct {
	URL string `json:"url"`
}

type visionChatRequest struct {
	Model           string          `json:"model"`
	Messages        []visionMessage `json:"messages"`
	MaxTokens       int             `json:"max_tokens"`
	ReasoningEffort string          `json:"reasoning_effort,omitempty"`
}

type visionChatResponse struct {
	Choices []struct {
		Message struct {
			Content string `json:"content"`
		} `json:"message"`
		FinishReason string `json:"finish_reason"`
	} `json:"choices"`
	Error *struct {
		Message string `json:"message"`
	} `json:"error"`
}

// Recognize 将图片转成 Base64，调用视觉模型并解析题干、答案、解析和可见错题标记。
func (p *OpenAIVisionProvider) Recognize(ctx context.Context, imageURL string) (*Result, error) {
	if p.apiKey == "" {
		return nil, fmt.Errorf("%s: API key 未配置", p.name)
	}
	if p.endpoint == "" || p.model == "" {
		return nil, fmt.Errorf("%s: OCR endpoint/model 未配置", p.name)
	}

	img, contentType, err := p.fetchImage(ctx, imageURL)
	if err != nil {
		return nil, err
	}
	mime, err := visionImageMIME(imageURL, contentType, img)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", p.name, err)
	}
	dataURL := "data:" + mime + ";base64," + base64.StdEncoding.EncodeToString(img)
	payload := visionChatRequest{
		Model: p.model,
		Messages: []visionMessage{{
			Role: "user",
			Content: []visionPart{
				{Type: "image_url", ImageURL: &visionImageURL{URL: dataURL}},
				{Type: "text", Text: visionOCRPrompt},
			},
		}},
		MaxTokens:       visionResponseMaxTokens,
		ReasoningEffort: p.reasoningEffort,
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		return nil, fmt.Errorf("%s: marshal request: %w", p.name, err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, p.endpoint, bytes.NewReader(raw))
	if err != nil {
		return nil, fmt.Errorf("%s: new request: %w", p.name, err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+p.apiKey)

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
		return nil, &RetryableError{Err: fmt.Errorf("%s status %d: %s", p.name, resp.StatusCode, truncate(body, 256))}
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%s status %d: %s", p.name, resp.StatusCode, truncate(body, 256))
	}

	var parsed visionChatResponse
	if err := json.Unmarshal(body, &parsed); err != nil {
		return nil, fmt.Errorf("%s: decode response: %w", p.name, err)
	}
	if parsed.Error != nil {
		return nil, fmt.Errorf("%s error: %s", p.name, parsed.Error.Message)
	}
	if len(parsed.Choices) == 0 {
		return nil, fmt.Errorf("%s: response 缺少 choices", p.name)
	}
	content := parsed.Choices[0].Message.Content
	if strings.TrimSpace(content) == "" {
		return nil, fmt.Errorf("%s: 视觉模型未返回内容 (finish_reason=%s)", p.name, parsed.Choices[0].FinishReason)
	}
	result, err := parseVisionOCRResult(content)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", p.name, err)
	}
	return result, nil
}

func (p *OpenAIVisionProvider) fetchImage(ctx context.Context, ref string) ([]byte, string, error) {
	if strings.HasPrefix(ref, "http://") || strings.HasPrefix(ref, "https://") {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, ref, nil)
		if err != nil {
			return nil, "", fmt.Errorf("%s: 非法图片 URL %q: %w", p.name, ref, err)
		}
		resp, err := p.fetch.Do(req)
		if err != nil {
			return nil, "", &RetryableError{Err: err}
		}
		defer resp.Body.Close()
		if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500 {
			return nil, "", &RetryableError{Err: fmt.Errorf("%s: 拉图 %q status %d", p.name, ref, resp.StatusCode)}
		}
		if resp.StatusCode != http.StatusOK {
			return nil, "", fmt.Errorf("%s: 拉图 %q status %d", p.name, ref, resp.StatusCode)
		}
		img, err := readVisionImage(resp.Body)
		if err != nil {
			if errors.Is(err, errInvalidVisionImage) {
				return nil, "", fmt.Errorf("%s: %w", p.name, err)
			}
			return nil, "", &RetryableError{Err: err}
		}
		return img, resp.Header.Get("Content-Type"), nil
	}

	if p.s3 == nil {
		if p.s3Err != nil {
			return nil, "", fmt.Errorf("%s: 对象存储配置错误: %w", p.name, p.s3Err)
		}
		return nil, "", fmt.Errorf("%s: image_url=%q 是 object_key 而非 URL，需为 ocr-svc 配置 OBJECT_STORAGE=s3 与 S3_*", p.name, ref)
	}
	rc, _, contentType, err := p.s3.Get(ctx, ref)
	if err != nil {
		if storage.IsNotFound(err) {
			return nil, "", fmt.Errorf("%s: 对象不存在 %s: %w", p.name, ref, err)
		}
		return nil, "", &RetryableError{Err: err}
	}
	defer rc.Close()
	img, err := readVisionImage(rc)
	if err != nil {
		if errors.Is(err, errInvalidVisionImage) {
			return nil, "", fmt.Errorf("%s: %w", p.name, err)
		}
		return nil, "", &RetryableError{Err: err}
	}
	return img, contentType, nil
}

func readVisionImage(r io.Reader) ([]byte, error) {
	img, err := io.ReadAll(io.LimitReader(r, maxImageBytes+1))
	if err != nil {
		return nil, err
	}
	if len(img) > maxImageBytes {
		return nil, fmt.Errorf("%w: 超过 10MB 上限", errInvalidVisionImage)
	}
	if len(img) == 0 {
		return nil, fmt.Errorf("%w: 内容为空", errInvalidVisionImage)
	}
	return img, nil
}

func visionImageMIME(ref, declared string, img []byte) (string, error) {
	if mime := strings.ToLower(strings.TrimSpace(strings.Split(declared, ";")[0])); strings.HasPrefix(mime, "image/") {
		return mime, nil
	}
	if mime := http.DetectContentType(img); strings.HasPrefix(mime, "image/") {
		return mime, nil
	}
	switch strings.ToLower(strings.TrimPrefix(filepath.Ext(ref), ".")) {
	case "jpg", "jpeg":
		return "image/jpeg", nil
	case "png":
		return "image/png", nil
	case "gif":
		return "image/gif", nil
	case "webp":
		return "image/webp", nil
	case "bmp":
		return "image/bmp", nil
	case "heic":
		return "image/heic", nil
	case "heif":
		return "image/heif", nil
	default:
		return "", errors.New("无法确定图片 MIME 类型")
	}
}

func parseVisionOCRResult(content string) (*Result, error) {
	start := strings.Index(content, "{")
	end := strings.LastIndex(content, "}")
	if start < 0 || end <= start {
		return nil, errors.New("视觉模型未返回 JSON 对象")
	}
	var result Result
	if err := json.Unmarshal([]byte(content[start:end+1]), &result); err != nil {
		return nil, fmt.Errorf("视觉模型结果 JSON 无效: %w", err)
	}
	result.Text = strings.TrimSpace(result.Text)
	result.Latex = strings.TrimSpace(result.Latex)
	result.Answer = strings.TrimSpace(result.Answer)
	result.Analysis = strings.TrimSpace(result.Analysis)
	result.MistakeMarks = normalizeMistakeMarks(result.MistakeMarks)
	result.IncorrectReason = strings.TrimSpace(result.IncorrectReason)
	for i := range result.Questions {
		question := &result.Questions[i]
		question.Text = strings.TrimSpace(question.Text)
		question.Latex = strings.TrimSpace(question.Latex)
		question.Answer = strings.TrimSpace(question.Answer)
		question.Analysis = strings.TrimSpace(question.Analysis)
		question.IncorrectReason = strings.TrimSpace(question.IncorrectReason)
		question.MistakeMarks = normalizeMistakeMarks(question.MistakeMarks)
		if question.Text == "" {
			question.Text = question.Latex
		}
		if question.Latex == "" {
			question.Latex = question.Text
		}
		if question.Text == "" {
			return nil, fmt.Errorf("视觉模型返回第 %d 题的空题干", i+1)
		}
		question.QuestionCount = 1
		question.Questions = nil
		result.MistakeMarks = append(result.MistakeMarks, question.MistakeMarks...)
		if question.LLMIncorrect != nil && *question.LLMIncorrect {
			result.LLMIncorrect = question.LLMIncorrect
			if result.IncorrectReason == "" {
				result.IncorrectReason = question.IncorrectReason
			}
		}
	}
	if len(result.Questions) > 0 {
		result.QuestionCount = len(result.Questions)
		result.MistakeMarks = normalizeMistakeMarks(result.MistakeMarks)
		if result.Text == "" {
			parts := make([]string, 0, len(result.Questions))
			for _, question := range result.Questions {
				parts = append(parts, question.Text)
			}
			result.Text = strings.Join(parts, "\n")
		}
		if result.Latex == "" {
			parts := make([]string, 0, len(result.Questions))
			for _, question := range result.Questions {
				parts = append(parts, question.Latex)
			}
			result.Latex = strings.Join(parts, "\n")
		}
	} else if result.QuestionCount < 0 {
		result.QuestionCount = 0
	}
	if result.Text == "" {
		result.Text = result.Latex
	}
	if result.Latex == "" {
		result.Latex = result.Text
	}
	if result.Text == "" {
		return nil, errors.New("视觉模型返回空题干")
	}
	return &result, nil
}

func normalizeMistakeMarks(values []string) []string {
	allowed := map[string]bool{"circle": true, "cross": true, "red_pen": true}
	seen := map[string]bool{}
	var marks []string
	for _, value := range values {
		mark := strings.ToLower(strings.TrimSpace(value))
		if !allowed[mark] || seen[mark] {
			continue
		}
		seen[mark] = true
		marks = append(marks, mark)
	}
	return marks
}

func visionEnv(key, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}
