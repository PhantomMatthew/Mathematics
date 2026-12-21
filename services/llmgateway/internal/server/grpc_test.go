package server

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	llmv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/router"
)

// ---- fakes ----

type fakeProvider struct {
	name   string
	models []provider.ModelInfo
	resp   *provider.ChatResponse
	err    error
	calls  int
}

func (f *fakeProvider) Chat(_ context.Context, model string, _ provider.ChatRequest) (*provider.ChatResponse, error) {
	f.calls++
	if f.err != nil {
		return nil, f.err
	}
	r := *f.resp
	r.Model = model
	return &r, nil
}
func (f *fakeProvider) Name() string                 { return f.name }
func (f *fakeProvider) Models() []provider.ModelInfo { return f.models }

type fakeQuotaStore struct {
	count int64
	err   error
}

func (f fakeQuotaStore) CountUserSuccessfulCallsToday(context.Context, pgtype.UUID) (int64, error) {
	return f.count, f.err
}

func newTestRouter(p provider.Provider, model string) *router.Router {
	return router.New(map[string]provider.Provider{p.Name(): p}, router.Config{
		Routes: map[string]router.Route{
			"generate_variant": {Primary: router.ModelRef{Provider: p.Name(), Model: model}},
		},
	})
}

func chatReq(userID string) *llmv1.ChatRequest {
	req := &llmv1.ChatRequest{
		TaskType: llmv1.TaskType_GENERATE_VARIANT,
		Messages: []*llmv1.ChatMessage{{Role: "user", Content: "hi"}},
	}
	if userID != "" {
		req.Metadata = map[string]string{"user_id": userID}
	}
	return req
}

// ---- estimateCost ----

func TestEstimateCost(t *testing.T) {
	p := &fakeProvider{name: "deepseek", models: []provider.ModelInfo{{
		ID: "deepseek-chat", InputPriceMicroPer1K: 100, OutputPriceMicroPer1K: 200,
	}}}
	r := newTestRouter(p, "deepseek-chat")

	cases := []struct {
		name           string
		prompt, output int
		want           int64
	}{
		{"整千精确", 1000, 1000, 300}, // 100 + 200
		{"混合精确", 1500, 2500, 650}, // 150 + 500
		{"不足一微向下舍入", 3, 0, 0},     // 0.3 → 0
		{"四舍五入进位", 5, 0, 1},       // 0.5 → 1
		{"输出侧进位", 0, 8, 2},        // 1.6 → 2
		{"零用量", 0, 0, 0},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := estimateCost(r, "deepseek", "deepseek-chat", provider.Usage{PromptTokens: c.prompt, OutputTokens: c.output})
			if got != c.want {
				t.Fatalf("estimateCost(%d,%d) = %d, want %d", c.prompt, c.output, got, c.want)
			}
		})
	}

	t.Run("未知 provider 返回 0", func(t *testing.T) {
		if got := estimateCost(r, "nope", "deepseek-chat", provider.Usage{PromptTokens: 1000}); got != 0 {
			t.Fatalf("got %d, want 0", got)
		}
	})
	t.Run("未知 model 返回 0", func(t *testing.T) {
		if got := estimateCost(r, "deepseek", "nope", provider.Usage{PromptTokens: 1000}); got != 0 {
			t.Fatalf("got %d, want 0", got)
		}
	})
}

// ---- 配额 ----

func TestChatQuotaExceeded(t *testing.T) {
	p := &fakeProvider{
		name:   "deepseek",
		models: []provider.ModelInfo{{ID: "deepseek-chat"}},
		resp:   &provider.ChatResponse{Content: "ok", Latency: time.Millisecond},
	}
	s := NewLLMGatewayServer(newTestRouter(p, "deepseek-chat"), nil, nil, 3)
	s.quota = fakeQuotaStore{count: 3} // 已达上限

	_, err := s.Chat(context.Background(), chatReq(uuid.NewString()))
	if status.Code(err) != codes.ResourceExhausted {
		t.Fatalf("code = %v, want ResourceExhausted (err=%v)", status.Code(err), err)
	}
	if p.calls != 0 {
		t.Fatalf("provider called %d times, want 0 (quota must short-circuit)", p.calls)
	}
}

func TestChatQuotaNotExceeded(t *testing.T) {
	p := &fakeProvider{
		name:   "deepseek",
		models: []provider.ModelInfo{{ID: "deepseek-chat", InputPriceMicroPer1K: 100, OutputPriceMicroPer1K: 200}},
		resp:   &provider.ChatResponse{Content: "ok", Usage: provider.Usage{PromptTokens: 1000, OutputTokens: 1000}, Latency: time.Millisecond},
	}
	s := NewLLMGatewayServer(newTestRouter(p, "deepseek-chat"), nil, nil, 3)
	s.quota = fakeQuotaStore{count: 2} // 还差一次

	resp, err := s.Chat(context.Background(), chatReq(uuid.NewString()))
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if p.calls != 1 {
		t.Fatalf("provider called %d times, want 1", p.calls)
	}
	if resp.CostMicroUsd != 300 {
		t.Fatalf("CostMicroUsd = %d, want 300", resp.CostMicroUsd)
	}
}

func TestChatQuotaZeroMeansUnlimited(t *testing.T) {
	p := &fakeProvider{
		name:   "deepseek",
		models: []provider.ModelInfo{{ID: "deepseek-chat"}},
		resp:   &provider.ChatResponse{Content: "ok", Latency: time.Millisecond},
	}
	s := NewLLMGatewayServer(newTestRouter(p, "deepseek-chat"), nil, nil, 0)
	s.quota = fakeQuotaStore{count: 1 << 40} // 即使计数巨大也不限

	if _, err := s.Chat(context.Background(), chatReq(uuid.NewString())); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
}

func TestChatAnonymousSkipsQuota(t *testing.T) {
	p := &fakeProvider{
		name:   "deepseek",
		models: []provider.ModelInfo{{ID: "deepseek-chat"}},
		resp:   &provider.ChatResponse{Content: "ok", Latency: time.Millisecond},
	}
	s := NewLLMGatewayServer(newTestRouter(p, "deepseek-chat"), nil, nil, 1)
	s.quota = fakeQuotaStore{count: 100} // 无 user_id 时不应触发

	if _, err := s.Chat(context.Background(), chatReq("")); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	// 非法 user_id 同样跳过配额
	if _, err := s.Chat(context.Background(), chatReq("not-a-uuid")); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
}

// ---- ListRoutes ----

func TestListRoutes(t *testing.T) {
	p := &fakeProvider{name: "deepseek", models: []provider.ModelInfo{{ID: "deepseek-chat"}}}
	fb := &fakeProvider{name: "qwen", models: []provider.ModelInfo{{ID: "qwen-plus"}}}
	r := router.New(map[string]provider.Provider{"deepseek": p, "qwen": fb}, router.Config{
		Routes: map[string]router.Route{
			"generate_variant": {
				Primary:  router.ModelRef{Provider: "deepseek", Model: "deepseek-chat"},
				Fallback: router.ModelRef{Provider: "qwen", Model: "qwen-plus"},
			},
			"grade_answer": {Primary: router.ModelRef{Provider: "deepseek", Model: "deepseek-chat"}},
		},
	})
	s := NewLLMGatewayServer(r, nil, nil, 0)

	resp, err := s.ListRoutes(context.Background(), &llmv1.ListRoutesRequest{})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(resp.Routes) != 3 {
		t.Fatalf("got %d routes, want 3 including the compatible learning_tutor route", len(resp.Routes))
	}
	// 按 task_type 排序：generate_variant 在前
	if resp.Routes[0].TaskType != "generate_variant" ||
		resp.Routes[0].Primary != "deepseek/deepseek-chat" ||
		resp.Routes[0].Fallback != "qwen/qwen-plus" {
		t.Fatalf("unexpected route[0]: %+v", resp.Routes[0])
	}
	if resp.Routes[0].CircuitOpen {
		t.Fatal("circuit should be closed before any failure")
	}
	if resp.Routes[1].Fallback != "" {
		t.Fatalf("route without fallback should have empty fallback, got %q", resp.Routes[1].Fallback)
	}
}

func TestChatLearningTutorNamedRouteAndCompatibility(t *testing.T) {
	kimi := &fakeProvider{name: "kimi", models: []provider.ModelInfo{{ID: "k3.1-pro-highspeed"}}, resp: &provider.ChatResponse{Content: "kimi"}}
	glm := &fakeProvider{name: "glm", models: []provider.ModelInfo{{ID: "glm-5.4"}}, resp: &provider.ChatResponse{Content: "glm"}}
	routes := map[string]router.Route{
		"generate_variant": {Primary: router.ModelRef{Provider: "kimi", Model: "k3.1-pro-highspeed"}},
		"learning_tutor": {
			Primary: router.ModelRef{Provider: "kimi", Model: "k3.1-pro-highspeed"},
			Alternatives: map[string]router.NamedRoute{
				"glm": {Label: "GLM", Primary: router.ModelRef{Provider: "glm", Model: "glm-5.4"}},
			},
		},
	}
	s := NewLLMGatewayServer(router.New(map[string]provider.Provider{"kimi": kimi, "glm": glm}, router.Config{Routes: routes}), nil, nil, 0)
	req := chatReq("")
	req.TaskType = llmv1.TaskType_LEARNING_TUTOR
	req.RouteId = "glm"
	resp, err := s.Chat(t.Context(), req)
	if err != nil || resp.Provider != "glm" || resp.Model != "glm-5.4" || glm.calls != 1 || kimi.calls != 0 {
		t.Fatalf("named tutor route was not selected: resp=%+v err=%v kimi=%d glm=%d", resp, err, kimi.calls, glm.calls)
	}
	req.RouteId = "not-configured"
	if _, err := s.Chat(t.Context(), req); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("non-whitelisted route accepted: %v", err)
	}

	compatible := NewLLMGatewayServer(router.New(map[string]provider.Provider{"kimi": kimi}, router.Config{Routes: map[string]router.Route{
		"generate_variant": {
			Primary: router.ModelRef{Provider: "kimi", Model: "k3.1-pro-highspeed"},
			Alternatives: map[string]router.NamedRoute{
				"glm": {Primary: router.ModelRef{Provider: "glm", Model: "glm-5.4"}},
			},
		},
	}}), nil, nil, 0)
	req.RouteId = ""
	if _, err := compatible.Chat(t.Context(), req); err != nil {
		t.Fatalf("legacy default tutor route did not fall back to generate_variant: %v", err)
	}
	listed, err := compatible.ListRoutes(t.Context(), &llmv1.ListRoutesRequest{})
	if err != nil {
		t.Fatal(err)
	}
	for _, route := range listed.Routes {
		if route.TaskType == "learning_tutor" && len(route.Alternatives) != 0 {
			t.Fatalf("legacy compatibility exposed unusable cross-task alternatives: %+v", route.Alternatives)
		}
	}
	req.RouteId = "glm"
	if _, err := compatible.Chat(t.Context(), req); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("legacy config allowed a cross-task named route: %v", err)
	}
}

// ---- GetUsageStats 降级与参数校验 ----

func TestGetUsageStatsNoDB(t *testing.T) {
	s := NewLLMGatewayServer(newTestRouter(&fakeProvider{name: "x"}, "m"), nil, nil, 0)
	_, err := s.GetUsageStats(context.Background(), &llmv1.GetUsageStatsRequest{})
	if status.Code(err) != codes.Unavailable {
		t.Fatalf("code = %v, want Unavailable", status.Code(err))
	}
}
