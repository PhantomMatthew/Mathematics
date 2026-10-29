package provider_test

// OpenAI 兼容 provider 的 embedding 能力单测：
// POST /embeddings 请求形态、响应解析、provider 级能力开关（supports_embeddings）。

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
)

func newFakeEmbedServer(t *testing.T, dims int) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/embeddings" {
			t.Errorf("path = %q, want /embeddings", r.URL.Path)
		}
		raw, _ := io.ReadAll(r.Body)
		var reqBody map[string]any
		if err := json.Unmarshal(raw, &reqBody); err != nil {
			t.Errorf("请求体不是合法 JSON: %v", err)
		}
		if reqBody["model"] != "text-embedding-v3" {
			t.Errorf("model = %v, want text-embedding-v3", reqBody["model"])
		}
		if reqBody["input"] != "解方程 x²-5x+6=0" {
			t.Errorf("input = %v", reqBody["input"])
		}
		vec := make([]float32, dims)
		for i := range vec {
			vec[i] = float32(i) * 0.001
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"data":  []any{map[string]any{"embedding": vec}},
			"usage": map[string]any{"prompt_tokens": 8},
		})
	}))
	t.Cleanup(srv.Close)
	return srv
}

func TestEmbedOpenAICompatible(t *testing.T) {
	srv := newFakeEmbedServer(t, 4)
	p := provider.NewOpenAICompatible("qwen", srv.URL, "k",
		[]provider.ModelInfo{{ID: "text-embedding-v3"}})

	resp, err := p.Embed(t.Context(), "text-embedding-v3", "解方程 x²-5x+6=0")
	if err != nil {
		t.Fatalf("Embed: %v", err)
	}
	if len(resp.Embedding) != 4 || resp.Embedding[2] != 0.002 {
		t.Fatalf("embedding 解析错误: %v", resp.Embedding)
	}
	if resp.Usage.PromptTokens != 8 {
		t.Fatalf("prompt tokens = %d, want 8", resp.Usage.PromptTokens)
	}
	if resp.Model != "text-embedding-v3" {
		t.Fatalf("model = %q", resp.Model)
	}
}

// DeepSeek 场景：supports_embeddings=false 时不作为 EMBED 候选，直接 Embed 也应报错。
func TestEmbedCapabilityFlagOff(t *testing.T) {
	srv := newFakeEmbedServer(t, 4)
	p := provider.NewOpenAICompatible("deepseek", srv.URL, "k",
		[]provider.ModelInfo{{ID: "deepseek-chat"}},
		provider.WithEmbeddingSupport(false))

	if p.SupportsEmbedding() {
		t.Fatal("SupportsEmbedding 应为 false")
	}
	if _, err := p.Embed(t.Context(), "deepseek-chat", "任意文本"); err == nil {
		t.Fatal("能力关闭时 Embed 应直接报错（路由层兜底外的第二道防线）")
	}
}

func TestEmbedDefaultCapabilityOn(t *testing.T) {
	p := provider.NewOpenAICompatible("qwen", "http://unused", "k", nil)
	if !p.SupportsEmbedding() {
		t.Fatal("OpenAI 兼容 provider 缺省应支持 embedding（DeepSeek 由配置显式关闭）")
	}
}
