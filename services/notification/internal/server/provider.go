package server

import (
	"context"
	"log"
	"sync"
)

// PushMessage 一次推送投递的全部输入。
type PushMessage struct {
	Platform string
	Token    string // APNs/FCM device token
	Title    string
	Body     string
	Data     map[string]string // 跳转载荷
}

// Provider 推送渠道抽象；HTTPProvider 按 platform 路由 APNs/FCM，Mock 供开发测试。
type Provider interface {
	Send(ctx context.Context, msg PushMessage) error
	Name() string
}

// MockProvider 记录发送意图，总是成功；供开发环境与冒烟测试使用。
type MockProvider struct {
	mu   sync.Mutex
	sent []PushMessage
}

func NewMockProvider() *MockProvider { return &MockProvider{} }

func (m *MockProvider) Name() string { return "mock" }

func (m *MockProvider) Send(_ context.Context, msg PushMessage) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.sent = append(m.sent, msg)
	return nil
}

// Sent 返回已记录消息的副本。
func (m *MockProvider) Sent() []PushMessage {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]PushMessage, len(m.sent))
	copy(out, m.sent)
	return out
}

func logIntent(platform, maskedToken, title string) {
	log.Printf("push intent: platform=%s token=%s title=%q", platform, maskedToken, title)
}
