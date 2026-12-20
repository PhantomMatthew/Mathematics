package provider

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"time"
)

// OpenAICompatibleProvider 承载所有 OpenAI 兼容端点：
// DeepSeek、Qwen、Kimi、GLM、Ollama/vLLM 等文本或兼容端点。
type OpenAICompatibleProvider struct {
	name    string
	baseURL string
	apiKey  string
	models  []ModelInfo
	client  *http.Client
	// supportsJSONSchema provider 级开关：false 时不下发 response_format，
	// 降级为 prompt 约定 + 响应提取校验（§9.2）。默认 true。
	supportsJSONSchema bool
	// supportsEmbedding provider 级开关：false 时该 provider 不参与 EMBED 路由
	// （DeepSeek 无 embeddings API）。默认 true。
	supportsEmbedding bool
	omitTemperature   bool
}

// Option 可选配置（函数选项模式，保持 NewOpenAICompatible 向后兼容）。
type Option func(*OpenAICompatibleProvider)

// WithJSONSchemaSupport 关闭/开启 provider 级 JSON Schema 结构化输出能力。
func WithJSONSchemaSupport(supported bool) Option {
	return func(p *OpenAICompatibleProvider) { p.supportsJSONSchema = supported }
}

// WithEmbeddingSupport 关闭/开启 provider 级 embedding 能力（EMBED 路由候选资格）。
func WithEmbeddingSupport(supported bool) Option {
	return func(p *OpenAICompatibleProvider) { p.supportsEmbedding = supported }
}

// WithTemperatureOmitted 用于固定 temperature 的模型，请求中不下发该字段。
func WithTemperatureOmitted(omit bool) Option {
	return func(p *OpenAICompatibleProvider) { p.omitTemperature = omit }
}

func NewOpenAICompatible(name, baseURL, apiKey string, models []ModelInfo, opts ...Option) *OpenAICompatibleProvider {
	p := &OpenAICompatibleProvider{
		name:               name,
		baseURL:            baseURL,
		apiKey:             apiKey,
		models:             models,
		client:             &http.Client{Timeout: 120 * time.Second},
		supportsJSONSchema: true,
		supportsEmbedding:  true,
	}
	for _, opt := range opts {
		opt(p)
	}
	return p
}

func (p *OpenAICompatibleProvider) Name() string            { return p.name }
func (p *OpenAICompatibleProvider) Models() []ModelInfo     { return p.models }
func (p *OpenAICompatibleProvider) SupportsEmbedding() bool { return p.supportsEmbedding }

func (p *OpenAICompatibleProvider) supportsStructured(model string) bool {
	for _, m := range p.models {
		if m.ID == model {
			return m.SupportsStructuredOutput
		}
	}
	return false
}

// ---- OpenAI wire 格式 ----

type chatCompletionsRequest struct {
	Model          string          `json:"model"`
	Messages       []Message       `json:"messages"`
	Temperature    float32         `json:"temperature,omitempty"`
	MaxTokens      int             `json:"max_tokens,omitempty"`
	ResponseFormat json.RawMessage `json:"response_format,omitempty"`
}

type chatCompletionsResponse struct {
	Choices []struct {
		Message Message `json:"message"`
	} `json:"choices"`
	Usage struct {
		PromptTokens     int `json:"prompt_tokens"`
		CompletionTokens int `json:"completion_tokens"`
	} `json:"usage"`
	Error *struct {
		Message string `json:"message"`
		Type    string `json:"type"`
	} `json:"error,omitempty"`
}

// RetryableError 幂等错误（429/5xx/超时），路由层据此换 provider 重试。
type RetryableError struct{ Err error }

func (e *RetryableError) Error() string { return e.Err.Error() }
func (e *RetryableError) Unwrap() error { return e.Err }

// 降级模式注入 system prompt 的自然语言格式约定（§9.2）。
const jsonSchemaPromptPrefix = "你只输出一个符合以下 JSON Schema 的 JSON 对象，不要输出任何解释、markdown 代码块或其他文字。JSON Schema："

// withSchemaPrompt 把 JSON Schema 要求以自然语言并入消息列表：
// 已有 system 消息则追加，否则在头部插入一条 system 消息。
func withSchemaPrompt(msgs []Message, schema string) []Message {
	instruction := jsonSchemaPromptPrefix + schema
	out := make([]Message, 0, len(msgs)+1)
	if len(msgs) > 0 && msgs[0].Role == "system" {
		out = append(out, Message{Role: "system", Content: msgs[0].Content + "\n\n" + instruction})
		msgs = msgs[1:]
	} else {
		out = append(out, Message{Role: "system", Content: instruction})
	}
	return append(out, msgs...)
}

// extractJSONObject 从模型输出中提取最外层 { ... } 子串并校验为 JSON 对象。
// 逐个 '{' 起按括号配平（跳过字符串与转义）取候选，首个能 Unmarshal 成对象者胜出。
func extractJSONObject(s string) (string, bool) {
	for i := 0; i < len(s); i++ {
		if s[i] != '{' {
			continue
		}
		depth, inStr, escaped := 0, false, false
		for j := i; j < len(s); j++ {
			c := s[j]
			switch {
			case escaped:
				escaped = false
			case inStr && c == '\\':
				escaped = true
			case c == '"':
				inStr = !inStr
			case inStr:
				// 字符串内的括号不计入配平
			case c == '{':
				depth++
			case c == '}':
				depth--
				if depth == 0 {
					candidate := s[i : j+1]
					var obj map[string]any
					if err := json.Unmarshal([]byte(candidate), &obj); err == nil {
						return candidate, true
					}
					j = len(s) // 该起点失败，换下一个 '{'
				}
			}
		}
	}
	return "", false
}

func (p *OpenAICompatibleProvider) Chat(ctx context.Context, model string, req ChatRequest) (*ChatResponse, error) {
	body := chatCompletionsRequest{
		Model:       model,
		Messages:    req.Messages,
		Temperature: req.Temperature,
		MaxTokens:   req.MaxTokens,
	}
	if p.omitTemperature {
		body.Temperature = 0
	}
	// 结构化输出：provider 级 supports_json_schema 与模型级 supports_structured_output
	// 同时为真才下发 response_format；否则走降级路径（§9.2）。
	degraded := false
	if req.ResponseJSONSchema != "" {
		if p.supportsJSONSchema && p.supportsStructured(model) {
			body.ResponseFormat = json.RawMessage(
				`{"type":"json_schema","json_schema":{"name":"response","schema":` + req.ResponseJSONSchema + `}}`)
		} else {
			// 降级：不带 response_format，把 Schema 要求写进 system prompt，
			// 响应做提取校验，坏 JSON 视为 provider 错误走 fallback 链。
			degraded = true
			body.Messages = withSchemaPrompt(req.Messages, req.ResponseJSONSchema)
		}
	}

	raw, err := json.Marshal(body)
	if err != nil {
		return nil, fmt.Errorf("marshal request: %w", err)
	}

	start := time.Now()
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost,
		p.baseURL+"/chat/completions", bytes.NewReader(raw))
	if err != nil {
		return nil, fmt.Errorf("new request: %w", err)
	}
	httpReq.Header.Set("Content-Type", "application/json")
	if p.apiKey != "" {
		httpReq.Header.Set("Authorization", "Bearer "+p.apiKey)
	}

	resp, err := p.client.Do(httpReq)
	if err != nil {
		return nil, &RetryableError{Err: err}
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, &RetryableError{Err: err}
	}

	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500 {
		return nil, &RetryableError{Err: fmt.Errorf("provider %s status %d: %s", p.name, resp.StatusCode, truncate(respBody, 256))}
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("provider %s status %d: %s", p.name, resp.StatusCode, truncate(respBody, 256))
	}

	var parsed chatCompletionsResponse
	if err := json.Unmarshal(respBody, &parsed); err != nil {
		return nil, fmt.Errorf("decode response: %w", err)
	}
	if parsed.Error != nil {
		return nil, fmt.Errorf("provider %s error: %s", p.name, parsed.Error.Message)
	}
	if len(parsed.Choices) == 0 {
		return nil, fmt.Errorf("provider %s: empty choices", p.name)
	}

	content := parsed.Choices[0].Message.Content
	if degraded {
		// 提取校验：取最外层 { ... } 子串能 Unmarshal 成对象才算成功，
		// 否则归类为可重试错误，路由层换 fallback provider 重试。
		extracted, ok := extractJSONObject(content)
		if !ok {
			return nil, &RetryableError{Err: fmt.Errorf("provider %s: 降级模式响应未包含合法 JSON 对象: %s", p.name, truncate([]byte(content), 256))}
		}
		content = extracted
	}

	return &ChatResponse{
		Content: content,
		Usage: Usage{
			PromptTokens: parsed.Usage.PromptTokens,
			OutputTokens: parsed.Usage.CompletionTokens,
		},
		Model:   model,
		Latency: time.Since(start),
	}, nil
}

// ---- OpenAI embeddings wire 格式 ----

type embeddingsRequest struct {
	Model string `json:"model"`
	Input string `json:"input"`
}

type embeddingsResponse struct {
	Data []struct {
		Embedding []float32 `json:"embedding"`
	} `json:"data"`
	Usage struct {
		PromptTokens int `json:"prompt_tokens"`
	} `json:"usage"`
	Error *struct {
		Message string `json:"message"`
		Type    string `json:"type"`
	} `json:"error,omitempty"`
}

// Embed 调 OpenAI 兼容 POST /embeddings（Qwen/DashScope text-embedding 系列同此格式）。
// supportsEmbedding=false 的 provider（DeepSeek）在路由层已被过滤，此处再兜底一次。
func (p *OpenAICompatibleProvider) Embed(ctx context.Context, model, input string) (*EmbedResponse, error) {
	if !p.supportsEmbedding {
		return nil, fmt.Errorf("provider %s does not support embeddings", p.name)
	}
	raw, err := json.Marshal(embeddingsRequest{Model: model, Input: input})
	if err != nil {
		return nil, fmt.Errorf("marshal request: %w", err)
	}

	start := time.Now()
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost,
		p.baseURL+"/embeddings", bytes.NewReader(raw))
	if err != nil {
		return nil, fmt.Errorf("new request: %w", err)
	}
	httpReq.Header.Set("Content-Type", "application/json")
	if p.apiKey != "" {
		httpReq.Header.Set("Authorization", "Bearer "+p.apiKey)
	}

	resp, err := p.client.Do(httpReq)
	if err != nil {
		return nil, &RetryableError{Err: err}
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, &RetryableError{Err: err}
	}
	if resp.StatusCode == http.StatusTooManyRequests || resp.StatusCode >= 500 {
		return nil, &RetryableError{Err: fmt.Errorf("provider %s status %d: %s", p.name, resp.StatusCode, truncate(respBody, 256))}
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("provider %s status %d: %s", p.name, resp.StatusCode, truncate(respBody, 256))
	}

	var parsed embeddingsResponse
	if err := json.Unmarshal(respBody, &parsed); err != nil {
		return nil, fmt.Errorf("decode response: %w", err)
	}
	if parsed.Error != nil {
		return nil, fmt.Errorf("provider %s error: %s", p.name, parsed.Error.Message)
	}
	if len(parsed.Data) == 0 || len(parsed.Data[0].Embedding) == 0 {
		return nil, fmt.Errorf("provider %s: empty embedding", p.name)
	}

	return &EmbedResponse{
		Embedding: parsed.Data[0].Embedding,
		Usage:     Usage{PromptTokens: parsed.Usage.PromptTokens},
		Model:     model,
		Latency:   time.Since(start),
	}, nil
}

func truncate(b []byte, n int) string {
	if len(b) > n {
		return string(b[:n])
	}
	return string(b)
}
