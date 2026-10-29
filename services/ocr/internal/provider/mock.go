package provider

import "context"

// MockProvider 罐头结果：本地开发与冒烟测试默认 provider（OCR_PROVIDER 未配置时使用）。
type MockProvider struct{}

func NewMockProvider() *MockProvider { return &MockProvider{} }

func (m *MockProvider) Name() string { return "mock" }

func (m *MockProvider) Recognize(_ context.Context, _ string) (*Result, error) {
	return &Result{
		Text:           "已知函数 f(x) = x^2 - 2x - 3，求 f(x) 的零点。",
		Latex:          "f(x)=x^{2}-2x-3",
		SuggestedKpIDs: []int64{1},
	}, nil
}
