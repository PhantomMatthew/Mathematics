package server

// EMBED 任务类型测试：路由（含能力过滤 fallback）、入参校验、确定性向量。

import (
	"context"
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	llmv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/router"
)

func embedReq() *llmv1.EmbedRequest {
	return &llmv1.EmbedRequest{TaskType: llmv1.TaskType_EMBED, Input: "解方程 x²-5x+6=0"}
}

func TestEmbedMockRoute(t *testing.T) {
	s := newMockServer()
	resp, err := s.Embed(context.Background(), embedReq())
	if err != nil {
		t.Fatalf("Embed: %v", err)
	}
	if resp.Provider != "mock-a" || resp.Model != "mock-embed" {
		t.Fatalf("路由应命中 mock-a/mock-embed: provider=%q model=%q", resp.Provider, resp.Model)
	}
	if len(resp.Embedding) != 1024 {
		t.Fatalf("向量维度 = %d, want 1024", len(resp.Embedding))
	}
	if resp.Degraded {
		t.Fatal("primary 命中不应标记 degraded")
	}
	// 确定性：同输入同向量
	resp2, err := s.Embed(context.Background(), embedReq())
	if err != nil {
		t.Fatalf("Embed: %v", err)
	}
	for i := range resp.Embedding {
		if resp.Embedding[i] != resp2.Embedding[i] {
			t.Fatal("同一输入两次 Embed 应产出完全一致的向量")
		}
	}
}

func TestEmbedValidatesRequest(t *testing.T) {
	s := newMockServer()
	// task_type 必须是 EMBED
	bad := embedReq()
	bad.TaskType = llmv1.TaskType_GENERATE_VARIANT
	if _, err := s.Embed(context.Background(), bad); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("code = %v, want InvalidArgument", status.Code(err))
	}
	// input 必填
	bad = embedReq()
	bad.Input = ""
	if _, err := s.Embed(context.Background(), bad); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("code = %v, want InvalidArgument", status.Code(err))
	}
}

func TestEmbedNoRoute(t *testing.T) {
	p := &fakeProvider{name: "deepseek", models: []provider.ModelInfo{{ID: "deepseek-chat"}}}
	r := router.New(map[string]provider.Provider{"deepseek": p}, router.Config{})
	s := NewLLMGatewayServer(r, nil, nil, 0)
	if _, err := s.Embed(context.Background(), embedReq()); status.Code(err) != codes.Unavailable {
		t.Fatalf("code = %v, want Unavailable", status.Code(err))
	}
}

// 能力过滤：primary（fakeProvider 无 Embedder 实现，模拟 DeepSeek 类 provider）
// 被跳过，落到支持 embedding 的 fallback，且标记 degraded。
func TestEmbedSkipsProviderWithoutCapability(t *testing.T) {
	noEmbed := &fakeProvider{name: "deepseek", models: []provider.ModelInfo{{ID: "deepseek-chat"}}}
	mock := provider.NewMock("qwen-mock", nil, nil)
	r := router.New(map[string]provider.Provider{"deepseek": noEmbed, "qwen-mock": mock}, router.Config{
		Routes: map[string]router.Route{
			"embed": {
				Primary:  router.ModelRef{Provider: "deepseek", Model: "deepseek-chat"},
				Fallback: router.ModelRef{Provider: "qwen-mock", Model: "mock-embed"},
			},
		},
	})
	s := NewLLMGatewayServer(r, nil, nil, 0)

	resp, err := s.Embed(context.Background(), embedReq())
	if err != nil {
		t.Fatalf("Embed 应 fallback 到支持 embedding 的 provider: %v", err)
	}
	if resp.Provider != "qwen-mock" || !resp.Degraded {
		t.Fatalf("provider=%q degraded=%v, want qwen-mock/true", resp.Provider, resp.Degraded)
	}
	if len(resp.Embedding) != 1024 {
		t.Fatalf("向量维度 = %d, want 1024", len(resp.Embedding))
	}
}
