package provider_test

// OpenAI 兼容 provider 的结构化输出降级单测（§9.2）：
// httptest 假 provider 验证降级路径请求形态与响应提取校验。

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
)

const testSchema = `{"type":"object","properties":{"answer":{"type":"string"}},"required":["answer"]}`

// newFakeServer 起一个假 OpenAI 端点，handler 可断言请求体并决定响应内容。
func newFakeServer(t *testing.T, handler func(reqBody map[string]any) string) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		var reqBody map[string]any
		if err := json.Unmarshal(raw, &reqBody); err != nil {
			t.Errorf("请求体不是合法 JSON: %v", err)
		}
		content := handler(reqBody)
		resp := map[string]any{
			"choices": []any{map[string]any{
				"message": map[string]any{"role": "assistant", "content": content},
			}},
			"usage": map[string]any{"prompt_tokens": 10, "completion_tokens": 5},
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(resp)
	}))
	t.Cleanup(srv.Close)
	return srv
}

func chatReq() provider.ChatRequest {
	return provider.ChatRequest{
		Messages: []provider.Message{
			{Role: "system", Content: "你是数学老师。"},
			{Role: "user", Content: "1+1=?"},
		},
		ResponseJSONSchema: testSchema,
	}
}

// 支持结构化输出时：正常下发 response_format，system prompt 不被改写。
func TestChatStructuredOutputSupported(t *testing.T) {
	srv := newFakeServer(t, func(reqBody map[string]any) string {
		rf, ok := reqBody["response_format"].(map[string]any)
		if !ok || rf["type"] != "json_schema" {
			t.Errorf("应下发 response_format json_schema: %v", reqBody["response_format"])
		}
		msgs := reqBody["messages"].([]any)
		sys := msgs[0].(map[string]any)["content"].(string)
		if sys != "你是数学老师。" {
			t.Errorf("system prompt 不应被改写: %q", sys)
		}
		return `{"answer":"2"}`
	})
	p := provider.NewOpenAICompatible("fake", srv.URL, "k",
		[]provider.ModelInfo{{ID: "m1", SupportsStructuredOutput: true}})

	resp, err := p.Chat(t.Context(), "m1", chatReq())
	if err != nil {
		t.Fatalf("Chat: %v", err)
	}
	if resp.Content != `{"answer":"2"}` {
		t.Fatalf("content 错误: %q", resp.Content)
	}
}

// 降级路径（supports_json_schema=false）：不带 response_format，
// Schema 并入 system prompt；响应为散文夹杂 JSON 时提取出 JSON 对象。
func TestChatDegradedExtractsJSON(t *testing.T) {
	srv := newFakeServer(t, func(reqBody map[string]any) string {
		if _, ok := reqBody["response_format"]; ok {
			t.Errorf("降级路径不应下发 response_format: %v", reqBody["response_format"])
		}
		msgs := reqBody["messages"].([]any)
		sys := msgs[0].(map[string]any)
		if sys["role"] != "system" {
			t.Errorf("首条消息应为 system: %v", sys)
		}
		content := sys["content"].(string)
		if !containsAll(content, "你是数学老师。", "JSON Schema", testSchema) {
			t.Errorf("system prompt 应包含原内容与自然语言 Schema 约定: %q", content)
		}
		return "好的，答案是：\n```json\n{\"answer\":\"2\"}\n```\n希望对你有帮助。"
	})
	p := provider.NewOpenAICompatible("fake", srv.URL, "k",
		[]provider.ModelInfo{{ID: "m1", SupportsStructuredOutput: true}},
		provider.WithJSONSchemaSupport(false))

	resp, err := p.Chat(t.Context(), "m1", chatReq())
	if err != nil {
		t.Fatalf("Chat: %v", err)
	}
	var obj map[string]any
	if err := json.Unmarshal([]byte(resp.Content), &obj); err != nil {
		t.Fatalf("返回 content 应为提取出的纯 JSON 对象: %q (%v)", resp.Content, err)
	}
	if obj["answer"] != "2" {
		t.Fatalf("提取结果错误: %v", obj)
	}
}

// 降级路径坏 JSON：提取校验失败，返回 *RetryableError 以触发路由层 fallback。
func TestChatDegradedBadJSONRetryable(t *testing.T) {
	srv := newFakeServer(t, func(_ map[string]any) string {
		return "抱歉，我无法回答这个问题。"
	})
	p := provider.NewOpenAICompatible("fake", srv.URL, "k",
		[]provider.ModelInfo{{ID: "m1", SupportsStructuredOutput: true}},
		provider.WithJSONSchemaSupport(false))

	_, err := p.Chat(t.Context(), "m1", chatReq())
	if err == nil {
		t.Fatal("坏 JSON 应返回错误")
	}
	var retryable *provider.RetryableError
	if !errors.As(err, &retryable) {
		t.Fatalf("坏 JSON 应归类为 RetryableError 走 fallback 链: %v", err)
	}
}

// 模型级 supports_structured_output=false 同样走降级（原 TODO 场景）。
func TestChatDegradedByModelCapability(t *testing.T) {
	srv := newFakeServer(t, func(reqBody map[string]any) string {
		if _, ok := reqBody["response_format"]; ok {
			t.Errorf("模型不支持时不应下发 response_format")
		}
		return `{"answer":"2"}`
	})
	p := provider.NewOpenAICompatible("fake", srv.URL, "k",
		[]provider.ModelInfo{{ID: "m1", SupportsStructuredOutput: false}})

	resp, err := p.Chat(t.Context(), "m1", chatReq())
	if err != nil {
		t.Fatalf("Chat: %v", err)
	}
	if resp.Content != `{"answer":"2"}` {
		t.Fatalf("content 错误: %q", resp.Content)
	}
}

// 无 JSON Schema 请求时降级逻辑不生效，原样透传。
func TestChatNoSchemaPassthrough(t *testing.T) {
	srv := newFakeServer(t, func(reqBody map[string]any) string {
		if _, ok := reqBody["response_format"]; ok {
			t.Errorf("无 Schema 请求不应带 response_format")
		}
		return "这是普通文本回答，不是 JSON。"
	})
	p := provider.NewOpenAICompatible("fake", srv.URL, "k",
		[]provider.ModelInfo{{ID: "m1"}},
		provider.WithJSONSchemaSupport(false))

	req := chatReq()
	req.ResponseJSONSchema = ""
	resp, err := p.Chat(t.Context(), "m1", req)
	if err != nil {
		t.Fatalf("Chat: %v", err)
	}
	if resp.Content != "这是普通文本回答，不是 JSON。" {
		t.Fatalf("content 应原样透传: %q", resp.Content)
	}
}

func TestChatOmitsTemperatureWhenProviderRequiresFixedValue(t *testing.T) {
	srv := newFakeServer(t, func(reqBody map[string]any) string {
		if _, ok := reqBody["temperature"]; ok {
			t.Errorf("固定 temperature 的 provider 不应收到该字段: %v", reqBody["temperature"])
		}
		return "ok"
	})
	p := provider.NewOpenAICompatible("kimi", srv.URL, "k",
		[]provider.ModelInfo{{ID: "kimi-k3"}}, provider.WithTemperatureOmitted(true))
	req := chatReq()
	req.ResponseJSONSchema = ""
	req.Temperature = 0.2
	if _, err := p.Chat(t.Context(), "kimi-k3", req); err != nil {
		t.Fatalf("Chat: %v", err)
	}
}

func containsAll(s string, subs ...string) bool {
	for _, sub := range subs {
		if !strings.Contains(s, sub) {
			return false
		}
	}
	return true
}
