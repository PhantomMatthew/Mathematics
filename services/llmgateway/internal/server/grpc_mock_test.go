package server

// mock provider 端到端测试：用 mock 配置装配 router + server，
// Chat RPC 走路由拿到确定性罐头响应（无真实 API key 的联调路径）。

import (
	"context"
	"encoding/json"
	"testing"

	llmv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/router"
)

// newMockServer 模拟「全部路由指向 mock 模型」的配置（config.example.yaml 末尾示例）。
// 交叉验证硬约束要求 verify 与 generate 的 provider 不同，故用两个 mock 实例。
func newMockServer() *LLMGatewayServer {
	mockA := provider.NewMock("mock-a", nil, nil)
	mockB := provider.NewMock("mock-b", nil, nil)
	r := router.New(map[string]provider.Provider{"mock-a": mockA, "mock-b": mockB}, router.Config{
		Routes: map[string]router.Route{
			"generate_variant":    {Primary: router.ModelRef{Provider: "mock-a", Model: "mock-generate"}},
			"verify_answer":       {Primary: router.ModelRef{Provider: "mock-b", Model: "mock-verify"}},
			"tag_knowledge_point": {Primary: router.ModelRef{Provider: "mock-a", Model: "mock-tag"}},
			"grade_answer":        {Primary: router.ModelRef{Provider: "mock-a", Model: "mock-grade"}},
			"arbitration":         {Primary: router.ModelRef{Provider: "mock-a", Model: "mock-arbitrate"}},
			"suggest_edges":       {Primary: router.ModelRef{Provider: "mock-a", Model: "mock-suggest-edges"}},
			"embed":               {Primary: router.ModelRef{Provider: "mock-a", Model: "mock-embed"}},
		},
	})
	return NewLLMGatewayServer(r, nil, nil, 0)
}

func mockChat(t *testing.T, s *LLMGatewayServer, tt llmv1.TaskType, excludeProvider string) *llmv1.ChatResponse {
	t.Helper()
	resp, err := s.Chat(context.Background(), &llmv1.ChatRequest{
		TaskType:        tt,
		Messages:        []*llmv1.ChatMessage{{Role: "user", Content: "联调请求"}},
		ExcludeProvider: excludeProvider,
	})
	if err != nil {
		t.Fatalf("Chat(%v): %v", tt, err)
	}
	var obj map[string]any
	if err := json.Unmarshal([]byte(resp.Content), &obj); err != nil {
		t.Fatalf("Chat(%v) 罐头应为合法 JSON 对象: %v\ncontent: %s", tt, err, resp.Content)
	}
	return resp
}

func TestChatMockGenerateVariantRoute(t *testing.T) {
	s := newMockServer()
	resp := mockChat(t, s, llmv1.TaskType_GENERATE_VARIANT, "")
	if resp.Provider != "mock-a" || resp.Model != "mock-generate" {
		t.Fatalf("路由应命中 mock-a/mock-generate: provider=%q model=%q", resp.Provider, resp.Model)
	}
	var payload struct {
		Variants []struct {
			Stem   string `json:"stem"`
			Answer string `json:"answer"`
		} `json:"variants"`
	}
	if err := json.Unmarshal([]byte(resp.Content), &payload); err != nil || len(payload.Variants) == 0 {
		t.Fatalf("generate_variant 罐头解析失败: %v", err)
	}
}

func TestChatMockVerifyHonorsExcludeProvider(t *testing.T) {
	s := newMockServer()
	// 交叉验证硬约束：exclude 生成方 mock-a；verify 路由本就指向 mock-b，双重验证路由选择
	resp := mockChat(t, s, llmv1.TaskType_VERIFY_ANSWER, "mock-a")
	if resp.Provider != "mock-b" || resp.Model != "mock-verify" {
		t.Fatalf("verify 应路由到 mock-b/mock-verify: provider=%q model=%q", resp.Provider, resp.Model)
	}
	var payload struct {
		Answer string `json:"answer"`
	}
	if err := json.Unmarshal([]byte(resp.Content), &payload); err != nil || payload.Answer == "" {
		t.Fatalf("verify_answer 罐头解析失败: %v", err)
	}
}

func TestChatMockAllRoutes(t *testing.T) {
	s := newMockServer()
	cases := []struct {
		tt      llmv1.TaskType
		wantKey string
		wantMod string
	}{
		{llmv1.TaskType_TAG_KP, "kp_ids", "mock-tag"},
		{llmv1.TaskType_GRADE_ANSWER, "is_correct", "mock-grade"},
		{llmv1.TaskType_ARBITRATION, "answer", "mock-arbitrate"},
		{llmv1.TaskType_SUGGEST_EDGES, "edges", "mock-suggest-edges"},
	}
	for _, c := range cases {
		resp := mockChat(t, s, c.tt, "")
		if resp.Model != c.wantMod {
			t.Errorf("%v: model = %q, want %q", c.tt, resp.Model, c.wantMod)
		}
		var obj map[string]json.RawMessage
		if err := json.Unmarshal([]byte(resp.Content), &obj); err != nil {
			t.Errorf("%v: %v", c.tt, err)
		} else if _, ok := obj[c.wantKey]; !ok {
			t.Errorf("%v: 罐头缺少键 %q: %s", c.tt, c.wantKey, resp.Content)
		}
	}
}
