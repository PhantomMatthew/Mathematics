package provider

import (
	"context"
	"fmt"
	"hash/fnv"
	"math"
)

// MockProvider 确定性罐头响应 provider（配置 type: mock 启用），
// 供无真实 API key 的本地联调与 CI 使用（对齐 services/ocr 的 MockProvider 先例）。
//
// 路由识别采用「模型 ID 区分」：路由表天然按 route → provider/model 分发，
// 给每条 route 配置对应的 mock-* 模型即可零侵入切换罐头响应：
//
//	mock-generate       → generate_variant（practice-svc 变式生成）
//	mock-verify         → verify_answer（交叉验证）
//	mock-arbitrate      → arbitration（交叉验证不一致时的仲裁）
//	mock-grade          → grade_answer（主观题判分）
//	mock-tag            → tag_knowledge_point（ocr-svc 知识点打标）
//	mock-suggest-edges  → suggest_edges（知识脉络边建议）
//	mock-embed          → embed（语义去重向量化；非罐头响应，见 Embed）
//	mock-tutor          → learning_tutor（引导辅导结构化响应，见 learning_mock.go）
//
// 罐头内容的字段名与消费方解析代码严格对齐：
//   - generate/verify/arbitrate/grade：services/practice/internal/prompts/prompts.go
//     （ParseVariants / ParseVerifyAnswer / ParseGradeResult）
//   - tag：services/ocr/internal/clients/llm.go（parseKpIDs）
//   - suggest_edges：暂无消费方，结构对齐 SEED_FORMAT.md §4 边格式
//
// Go internal 规则禁止此处 import 消费方解析器，消费方解析结构变更时
// 必须同步更新本文件的罐头内容与 mock_test.go 的镜像结构。
//
// 交叉验证硬约束（verify 的 provider 必须 ≠ 生成方）在 mock 下同样生效：
// 配置两个 mock 实例（如 mock-a/mock-b），verify_answer 路由指向另一个实例。
type MockProvider struct {
	name      string
	models    []ModelInfo
	responses map[string]string // model ID → 罐头响应
}

// 各路由默认罐头响应。generate 的变式答案固定为 "B"，与 mock-verify /
// mock-arbitrate 的答案一致，保证交叉验证链路在联调中走通（grading.Equal 命中）。
const (
	mockModelGenerate     = "mock-generate"
	mockModelVerify       = "mock-verify"
	mockModelArbitrate    = "mock-arbitrate"
	mockModelGrade        = "mock-grade"
	mockModelTag          = "mock-tag"
	mockModelSuggestEdges = "mock-suggest-edges"
	mockModelEmbed        = "mock-embed"
	mockModelTutor        = "mock-tutor"
	mockModelMnemonic     = "mock-mnemonic"
	mockGenerateResponse  = `{"variants":[` +
		`{"stem":"方程 x - 2 = 0 的解是（ ）",` +
		`"options":[{"key":"A","text":"x = -2"},{"key":"B","text":"x = 2"},{"key":"C","text":"x = 0"},{"key":"D","text":"x = 1/2"}],` +
		`"answer":"B","solution":"移项得 x = 2，故选 B。"},` +
		`{"stem":"函数 f(x) = x - 2 的零点是（ ）",` +
		`"options":[{"key":"A","text":"-2"},{"key":"B","text":"2"},{"key":"C","text":"0"},{"key":"D","text":"1"}],` +
		`"answer":"B","solution":"令 f(x) = 0 得 x = 2，故选 B。"}` +
		`]}`
	mockVerifyResponse       = `{"answer":"B"}`
	mockArbitrateResponse    = `{"answer":"B"}`
	mockGradeResponse        = `{"is_correct":true,"comment":"最终答案与标准答案等价，判对。（mock 罐头响应）"}`
	mockTagResponse          = `{"kp_ids":[1]}`
	mockSuggestEdgesResponse = `{"edges":[{"from":"math.junior.8.4.2","to":"math.junior.9.2.1","type":"PREREQUISITE","weight":1.0,"note":"一元二次方程的求解依赖因式分解。（mock 罐头响应）"}]}`
)

// defaultMockResponses 内置罐头响应表（model ID → content）。
var defaultMockResponses = map[string]string{
	mockModelGenerate:     mockGenerateResponse,
	mockModelVerify:       mockVerifyResponse,
	mockModelArbitrate:    mockArbitrateResponse,
	mockModelGrade:        mockGradeResponse,
	mockModelTag:          mockTagResponse,
	mockModelSuggestEdges: mockSuggestEdgesResponse,
}

// defaultMockModels 配置里省略 models 时的默认模型清单。
// 价格为 0（计量成本估算为 0），支持结构化输出标记仅作展示，mock 不下发请求。
func defaultMockModels() []ModelInfo {
	ids := []string{
		mockModelGenerate, mockModelVerify, mockModelArbitrate,
		mockModelGrade, mockModelTag, mockModelSuggestEdges, mockModelEmbed, mockModelTutor, mockModelMnemonic,
	}
	models := make([]ModelInfo, len(ids))
	for i, id := range ids {
		models[i] = ModelInfo{ID: id, ContextWindow: 32768, SupportsStructuredOutput: true}
	}
	return models
}

// NewMock 创建 mock provider。models 为空时使用默认 mock-* 模型清单；
// overrides 按模型 ID 覆盖罐头响应（缺省用内置），用于联调不同场景
// （如让 verify 返回不一致答案以走仲裁路径）。
func NewMock(name string, models []ModelInfo, overrides map[string]string) *MockProvider {
	if len(models) == 0 {
		models = defaultMockModels()
	}
	responses := make(map[string]string, len(defaultMockResponses)+len(overrides))
	for k, v := range defaultMockResponses {
		responses[k] = v
	}
	for k, v := range overrides {
		responses[k] = v
	}
	return &MockProvider{name: name, models: models, responses: responses}
}

func (m *MockProvider) Name() string        { return m.name }
func (m *MockProvider) Models() []ModelInfo { return m.models }

// Chat 按模型 ID 返回罐头响应；显式版本化学习任务使用其独立结构化契约。
// token 用量按字节数估算（确定性），便于计量链路联调。
func (m *MockProvider) Chat(_ context.Context, model string, req ChatRequest) (*ChatResponse, error) {
	if response, handled, err := m.learningChat(model, req); handled {
		return response, err
	}
	content, ok := m.responses[model]
	if !ok {
		// 非幂等错误：路由层不 fallback，直接暴露配置错误
		return nil, fmt.Errorf("mock provider %s: no canned response for model %q", m.name, model)
	}
	promptBytes := 0
	for _, msg := range req.Messages {
		promptBytes += len(msg.Content)
	}
	return &ChatResponse{
		Content: content,
		Usage: Usage{
			PromptTokens: promptBytes/4 + 1,
			OutputTokens: len(content)/4 + 1,
		},
		Model: model,
	}, nil
}

func (m *MockProvider) SupportsEmbedding() bool { return true }

func (m *MockProvider) hasModel(model string) bool {
	for _, mi := range m.models {
		if mi.ID == model {
			return true
		}
	}
	return false
}

// MockEmbedDims mock 向量维度，与 generated_problems.embedding VECTOR(1024) 对齐。
const MockEmbedDims = 1024

// Embed 语义保真的确定性向量化：hashing trick——字符 unigram + bigram
// 散列进 MockEmbedDims 维向量（带符号叠加）+ L2 归一化。共享特征越多的文本
// 余弦相似度越高，因此「相似题干高相似 / 无关题干低相似」离线可测，
// 语义去重逻辑无需真实 embedding API 即可联调。同一输入永远同一向量。
func (m *MockProvider) Embed(_ context.Context, model, input string) (*EmbedResponse, error) {
	if !m.hasModel(model) {
		// 非幂等错误：路由层不 fallback，直接暴露配置错误（与 Chat 同策略）
		return nil, fmt.Errorf("mock provider %s: no model %q", m.name, model)
	}
	vec := make([]float32, MockEmbedDims)
	runes := []rune(input)
	add := func(tok string) {
		h := fnv64(tok)
		idx := h % MockEmbedDims
		if h&(1<<32) != 0 { // 用高位做符号位，与桶位分离避免系统性偏置
			vec[idx]--
		} else {
			vec[idx]++
		}
	}
	for i, r := range runes {
		add(string(r)) // unigram：放大长文本中少量字符差异的相似度
		if i+1 < len(runes) {
			add(string(runes[i : i+2])) // bigram：捕捉局部语序（对中文题干有效，无需分词）
		}
	}
	var norm float64
	for _, x := range vec {
		norm += float64(x) * float64(x)
	}
	if norm > 0 {
		inv := float32(1 / math.Sqrt(norm))
		for i := range vec {
			vec[i] *= inv
		}
	}
	return &EmbedResponse{
		Embedding: vec,
		Usage:     Usage{PromptTokens: len(input)/4 + 1}, // 字节数估算（确定性，对齐 Chat）
		Model:     model,
	}, nil
}

func fnv64(s string) uint64 {
	h := fnv.New64a()
	_, _ = h.Write([]byte(s))
	return h.Sum64()
}
