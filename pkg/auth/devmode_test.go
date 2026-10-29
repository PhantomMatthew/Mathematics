package auth

import (
	"strings"
	"testing"

	"github.com/google/uuid"
)

func TestNewServerManagerFailClosed(t *testing.T) {
	// 非 dev 模式：空 / 短 / 已知 dev 值全部拒绝
	for _, secret := range []string{"", "short", "devstack-local-secret"} {
		if _, err := NewServerManager(secret, "mistake-app", false); err == nil {
			t.Errorf("非 dev 模式应拒绝 secret=%q", secret)
		}
	}
	// 31 字节也拒绝（边界）
	if _, err := NewServerManager(strings.Repeat("a", 31), "mistake-app", false); err == nil {
		t.Error("31 字节应拒绝")
	}
	// 32 字节随机值放行
	if _, err := NewServerManager(strings.Repeat("a", 32), "mistake-app", false); err != nil {
		t.Errorf("32 字节应放行: %v", err)
	}
	// dev 模式：空密钥放行（x-user-id 回退由拦截器承担）
	if _, err := NewServerManager("", "mistake-app", true); err != nil {
		t.Errorf("dev 模式空密钥应放行: %v", err)
	}
	// dev 模式带密钥也放行（devstack 形态）
	if _, err := NewServerManager("devstack-local-secret", "mistake-app", true); err != nil {
		t.Errorf("dev 模式 dev 密钥应放行: %v", err)
	}
}

func TestDevModeFromEnv(t *testing.T) {
	if DevModeFromEnv() {
		t.Fatal("缺省应关闭")
	}
	t.Setenv(DevModeEnv, "1")
	if DevModeFromEnv() {
		t.Fatal("仅 \"true\" 开启")
	}
	t.Setenv(DevModeEnv, "true")
	if !DevModeFromEnv() {
		t.Fatal("\"true\" 应开启")
	}
}

// 空密钥 Manager 不得验签任何 token（含空密钥自签的），堵死 fail-open 路径。
func TestEmptySecretNeverVerifies(t *testing.T) {
	m := NewManager("", "mistake-app")
	// 用空密钥签一个结构合法的 token（签名本身能算出来，但验签必须拒绝）
	tok, err := m.sign(uuid.New(), uuid.Nil, "", TokenAccess, DefaultAccessTTL)
	if err != nil {
		t.Fatalf("sign: %v", err)
	}
	if _, err := m.ParseServer(tok); err == nil {
		t.Error("空密钥 token 不应通过 ParseServer")
	}
	if _, err := m.Parse(tok, TokenAccess); err == nil {
		t.Error("空密钥 token 不应通过 Parse")
	}
}
