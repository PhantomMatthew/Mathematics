package provider_test

// mock provider 的 embedding 实现（hashing trick：字符 bigram 散列进 1024 维 + L2 归一化）
// 语义保真验证：确定性、相似文本高余弦相似度、无关文本低相似度、单位范数。

import (
	"math"
	"testing"

	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
)

func cosine(a, b []float32) float64 {
	var dot, na, nb float64
	for i := range a {
		dot += float64(a[i]) * float64(b[i])
		na += float64(a[i]) * float64(a[i])
		nb += float64(b[i]) * float64(b[i])
	}
	if na == 0 || nb == 0 {
		return 0
	}
	return dot / (math.Sqrt(na) * math.Sqrt(nb))
}

func embed(t *testing.T, p *provider.MockProvider, input string) []float32 {
	t.Helper()
	resp, err := p.Embed(t.Context(), "mock-embed", input)
	if err != nil {
		t.Fatalf("Embed(%q): %v", input, err)
	}
	if len(resp.Embedding) != provider.MockEmbedDims {
		t.Fatalf("维度 = %d, want %d", len(resp.Embedding), provider.MockEmbedDims)
	}
	if resp.Usage.PromptTokens <= 0 {
		t.Fatalf("prompt tokens 应为正: %+v", resp.Usage)
	}
	return resp.Embedding
}

func TestMockEmbedDeterministic(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	a := embed(t, p, "解方程 x²-5x+6=0")
	b := embed(t, p, "解方程 x²-5x+6=0")
	for i := range a {
		if a[i] != b[i] {
			t.Fatalf("同一输入两次向量化不一致: dim %d: %v vs %v", i, a[i], b[i])
		}
	}
}

func TestMockEmbedUnitNorm(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	v := embed(t, p, "函数 f(x) = x - 2 的零点")
	var norm float64
	for _, x := range v {
		norm += float64(x) * float64(x)
	}
	if math.Abs(math.Sqrt(norm)-1) > 1e-5 {
		t.Fatalf("L2 范数应为 1, got %v", math.Sqrt(norm))
	}
}

// 语义保真：差一个数字的题干余弦相似度应显著高于完全无关文本，
// 语义去重阈值（0.92）落在两者之间，离线可测。
func TestMockEmbedSemanticFidelity(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	base := embed(t, p, "已知关于 x 的一元二次方程 x²-5x+6=0，求这个方程的两个实数根")
	similar := embed(t, p, "已知关于 x 的一元二次方程 x²-5x+7=0，求这个方程的两个实数根")
	distant := embed(t, p, "苹果香蕉橘子西瓜葡萄菠萝芒果荔枝龙眼榴莲山竹椰子枇杷杨梅")

	simHi := cosine(base, similar)
	simLo := cosine(base, distant)
	t.Logf("similar=%.4f distant=%.4f", simHi, simLo)
	if simHi <= 0.92 {
		t.Fatalf("相似题干余弦相似度应 > 0.92（语义去重阈值）, got %.4f", simHi)
	}
	if simLo >= 0.5 {
		t.Fatalf("无关题干余弦相似度应 < 0.5, got %.4f", simLo)
	}
}

func TestMockEmbedUnknownModel(t *testing.T) {
	p := provider.NewMock("mock", nil, nil)
	if _, err := p.Embed(t.Context(), "mock-nope", "任意输入"); err == nil {
		t.Fatal("未知模型应返回错误（非 RetryableError，直接暴露配置问题）")
	}
}

func TestMockSupportsEmbedding(t *testing.T) {
	var p interface {
		SupportsEmbedding() bool
	} = provider.NewMock("mock", nil, nil)
	if !p.SupportsEmbedding() {
		t.Fatal("mock provider 应声明支持 embedding")
	}
}
