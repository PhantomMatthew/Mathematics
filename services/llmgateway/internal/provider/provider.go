// Package provider 定义 LLM 供应商抽象（ARCHITECTURE.md §9.2）。
// DeepSeek / Qwen / Kimi / GLM / 本地模型（Ollama/vLLM）均可使用 OpenAI 兼容 API，
// 由 OpenAICompatibleProvider 一个实现承载，配置即实例。
package provider

import (
	"context"
	"time"
)

// ChatRequest 网关内部统一请求模型，不绑定任何厂商 API 格式。
type ChatRequest struct {
	Messages    []Message
	Temperature float32
	MaxTokens   int
	// ResponseJSONSchema 结构化输出约束（JSON Schema 字符串）。
	// 不支持 json mode 的 provider 由适配层降级为 prompt 约定 + 提取校验。
	ResponseJSONSchema string
	Metadata           map[string]string
}

type Message struct {
	Role    string `json:"role"` // system / user / assistant
	Content string `json:"content"`
}

type ChatResponse struct {
	Content string
	Usage   Usage
	Model   string
	Latency time.Duration
}

// EmbedResponse 一次向量化调用的结果（embedding 无 output tokens）。
type EmbedResponse struct {
	Embedding []float32
	Usage     Usage
	Model     string
	Latency   time.Duration
}

// Embedder embedding 能力接口。只有实现它的 provider 才能承接 EMBED 路由；
// 路由层同时看 SupportsEmbedding 能力标记（DeepSeek 无 embeddings API，
// 配置 supports_embeddings: false 后不再作为 EMBED 候选）。
type Embedder interface {
	Embed(ctx context.Context, model, input string) (*EmbedResponse, error)
}

// EmbeddingSupporter provider 级 embedding 能力标记（配置驱动）。
// 与 supports_json_schema 同模式：缺省支持，显式关闭后 EMBED 路由跳过该 provider。
type EmbeddingSupporter interface {
	SupportsEmbedding() bool
}

type Usage struct {
	PromptTokens int
	OutputTokens int
}

type ModelInfo struct {
	ID                       string
	ContextWindow            int
	InputPriceMicroPer1K     int64 // 微美元/千 token，计量用
	OutputPriceMicroPer1K    int64
	SupportsStructuredOutput bool
}

// Provider 供应商适配器接口。实现必须是并发安全的。
type Provider interface {
	Chat(ctx context.Context, model string, req ChatRequest) (*ChatResponse, error)
	Name() string
	Models() []ModelInfo
}
