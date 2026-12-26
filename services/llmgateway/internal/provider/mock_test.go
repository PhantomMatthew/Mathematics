package provider_test

// MockProvider 罐头响应与消费方解析器的契约测试。
//
// 消费方解析器位于 services/practice/internal/prompts 与
// services/ocr/internal/clients，Go internal 规则禁止跨 services 引用，
// 此处复制最小解析结构（镜像结构）做 JSON unmarshal 断言。
// 【保持同步的责任】修改下列消费方解析代码时，必须同步本测试与 mock.go：
//   - practice: ParseVariants / ValidateFormat / ParseVerifyAnswer / ParseGradeResult
//   - ocr:      parseKpIDs（services/ocr/internal/clients/llm.go）

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
)

// ---- 消费方解析结构的镜像（勿加业务逻辑，仅对齐字段名） ----

// 镜像 services/practice/internal/prompts Variant / Option。
type mirrorVariant struct {
	Stem     string         `json:"stem"`
	Options  []mirrorOption `json:"options,omitempty"`
	Answer   string         `json:"answer"`
	Solution string         `json:"solution"`
}

type mirrorOption struct {
	Key  string `json:"key"`
	Text string `json:"text"`
}

func chat(t *testing.T, p provider.Provider, model string) string {
	t.Helper()
	resp, err := p.Chat(t.Context(), model, provider.ChatRequest{
		Messages: []provider.Message{{Role: "user", Content: "任意输入"}},
	})
	if err != nil {
		t.Fatalf("Chat(%s): %v", model, err)
	}
	if resp.Model != model {
		t.Fatalf("resp.Model = %q, want %q", resp.Model, model)
	}
	if resp.Usage.PromptTokens <= 0 || resp.Usage.OutputTokens <= 0 {
		t.Fatalf("usage 应为正（计量链路联调用）: %+v", resp.Usage)
	}
	return resp.Content
}

// generate_variant：罐头必须能被 ParseVariants 接受，且过 ValidateFormat
// （stem/answer/solution 非空、选项 key 唯一、单字母答案落在选项中）。
func TestMockGenerateParsesAndValidates(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	content := chat(t, p, "mock-generate")

	var payload struct {
		Variants []mirrorVariant `json:"variants"`
	}
	if err := json.Unmarshal([]byte(content), &payload); err != nil {
		t.Fatalf("ParseVariants 镜像解析失败: %v\ncontent: %s", err, content)
	}
	if len(payload.Variants) == 0 {
		t.Fatal("variants 不能为空（pipeline 对空列表回队重试）")
	}
	for i, v := range payload.Variants {
		if strings.TrimSpace(v.Stem) == "" || strings.TrimSpace(v.Answer) == "" || strings.TrimSpace(v.Solution) == "" {
			t.Fatalf("variant[%d] stem/answer/solution 不能为空: %+v", i, v)
		}
		seen := map[string]bool{}
		for _, o := range v.Options {
			if o.Key == "" || seen[o.Key] {
				t.Fatalf("variant[%d] 选项 key 非法: %+v", i, v.Options)
			}
			seen[o.Key] = true
		}
		if ans := strings.ToUpper(strings.TrimSpace(v.Answer)); len([]rune(ans)) == 1 && len(v.Options) > 0 && !seen[ans] {
			t.Fatalf("variant[%d] 答案 %q 不在选项中", i, v.Answer)
		}
	}
}

// verify_answer / arbitration：ParseVerifyAnswer 提取 {"answer": "..."}。
// 且答案必须与 generate 罐头的变式答案一致，交叉验证链路才能走通。
func TestMockVerifyMatchesGenerateAnswers(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)

	parseAnswer := func(raw string) string {
		t.Helper()
		var payload struct {
			Answer string `json:"answer"`
		}
		if err := json.Unmarshal([]byte(raw), &payload); err != nil {
			t.Fatalf("ParseVerifyAnswer 镜像解析失败: %v\nraw: %s", err, raw)
		}
		if payload.Answer == "" {
			t.Fatalf("answer 不能为空: %s", raw)
		}
		return payload.Answer
	}

	verifyAnswer := parseAnswer(chat(t, p, "mock-verify"))
	arbAnswer := parseAnswer(chat(t, p, "mock-arbitrate"))

	var gen struct {
		Variants []mirrorVariant `json:"variants"`
	}
	if err := json.Unmarshal([]byte(chat(t, p, "mock-generate")), &gen); err != nil {
		t.Fatalf("generate 罐头解析失败: %v", err)
	}
	norm := func(s string) string { return strings.ToUpper(strings.TrimSpace(s)) }
	for i, v := range gen.Variants {
		if norm(v.Answer) != norm(verifyAnswer) {
			t.Fatalf("variant[%d] 答案 %q 与 mock-verify 答案 %q 不一致（交叉验证会走仲裁/丢弃）", i, v.Answer, verifyAnswer)
		}
		if norm(v.Answer) != norm(arbAnswer) {
			t.Fatalf("variant[%d] 答案 %q 与 mock-arbitrate 答案 %q 不一致", i, v.Answer, arbAnswer)
		}
	}
}

// grade_answer：ParseGradeResult 要求 is_correct 字段存在（缺失视为解析失败）。
func TestMockGradeParses(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	var payload struct {
		IsCorrect *bool  `json:"is_correct"`
		Comment   string `json:"comment"`
	}
	if err := json.Unmarshal([]byte(chat(t, p, "mock-grade")), &payload); err != nil {
		t.Fatalf("ParseGradeResult 镜像解析失败: %v", err)
	}
	if payload.IsCorrect == nil {
		t.Fatal("is_correct 缺失会被 ParseGradeResult 判为解析失败")
	}
}

// tag_knowledge_point：ocr-svc parseKpIDs 提取 {"kp_ids": [...]}。
func TestMockTagParses(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	var payload struct {
		KpIDs []int64 `json:"kp_ids"`
	}
	if err := json.Unmarshal([]byte(chat(t, p, "mock-tag")), &payload); err != nil {
		t.Fatalf("parseKpIDs 镜像解析失败: %v", err)
	}
	if len(payload.KpIDs) == 0 {
		t.Fatal("kp_ids 为空时打标链路虽可容忍，但罐头应给出非空示例便于联调")
	}
}

// suggest_edges：暂无消费方，结构对齐 SEED_FORMAT.md §4 边格式。
func TestMockSuggestEdgesParses(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	var payload struct {
		Edges []struct {
			From   string  `json:"from"`
			To     string  `json:"to"`
			Type   string  `json:"type"`
			Weight float64 `json:"weight"`
		} `json:"edges"`
	}
	if err := json.Unmarshal([]byte(chat(t, p, "mock-suggest-edges")), &payload); err != nil {
		t.Fatalf("suggest_edges 罐头解析失败: %v", err)
	}
	if len(payload.Edges) == 0 {
		t.Fatal("edges 不能为空")
	}
	for i, e := range payload.Edges {
		if e.From == "" || e.To == "" || e.Type == "" {
			t.Fatalf("edge[%d] from/to/type 不能为空: %+v", i, e)
		}
	}
}

// ---- provider 行为 ----

func TestMockDeterministic(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	req := provider.ChatRequest{Messages: []provider.Message{{Role: "user", Content: "同一输入"}}}
	r1, err1 := p.Chat(t.Context(), "mock-grade", req)
	r2, err2 := p.Chat(t.Context(), "mock-grade", req)
	if err1 != nil || err2 != nil {
		t.Fatalf("Chat: %v / %v", err1, err2)
	}
	if r1.Content != r2.Content || r1.Usage != r2.Usage {
		t.Fatal("同一输入多次调用应产出完全一致的内容与用量")
	}
}

func TestMockOverride(t *testing.T) {
	p := provider.NewMock("mock", nil, map[string]string{"mock-verify": `{"answer":"C"}`})
	if got := chat(t, p, "mock-verify"); got != `{"answer":"C"}` {
		t.Fatalf("覆盖未生效: %q", got)
	}
	// 未覆盖的模型仍用内置罐头
	if got := chat(t, p, "mock-grade"); !strings.Contains(got, "is_correct") {
		t.Fatalf("内置罐头丢失: %q", got)
	}
}

func TestMockUnknownModel(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	if _, err := p.Chat(t.Context(), "mock-nope", provider.ChatRequest{}); err == nil {
		t.Fatal("未知模型应返回错误（非 RetryableError，直接暴露配置问题）")
	}
}

func TestMockDefaultModels(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	want := []string{"mock-generate", "mock-verify", "mock-arbitrate", "mock-grade", "mock-tag", "mock-suggest-edges", "mock-embed", "mock-tutor", "mock-mnemonic"}
	models := p.Models()
	if len(models) != len(want) {
		t.Fatalf("默认模型数 = %d, want %d", len(models), len(want))
	}
	for i, id := range want {
		if models[i].ID != id {
			t.Fatalf("models[%d].ID = %q, want %q", i, models[i].ID, id)
		}
	}
	if p.Name() != "mock" {
		t.Fatalf("Name() = %q, want mock", p.Name())
	}
}
