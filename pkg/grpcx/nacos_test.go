// Nacos 集成测试：需要本地 Nacos（默认 localhost:8848）。
// 由 NACOS_ADDR 环境变量门控，未设置时 t.Skip。
package grpcx

import (
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"testing"
	"time"
)

func nacosHTTPBase(t *testing.T) string {
	t.Helper()
	addr := os.Getenv("NACOS_ADDR")
	if addr == "" {
		t.Skip("未设置 NACOS_ADDR，跳过 Nacos 集成测试")
	}
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		host, port = addr, "8848"
	}
	return fmt.Sprintf("http://%s:%s", host, port)
}

// listInstances 调用 Nacos OpenAPI 查询实例列表，返回实例 IP:Port 集合。
// 注：Nacos 3.x 已移除 v1 API（返回 501），此处使用 v3 API。
func listInstances(t *testing.T, base, serviceName string) map[string]bool {
	t.Helper()
	resp, err := http.Get(fmt.Sprintf("%s/nacos/v3/client/ns/instance/list?serviceName=%s", base, serviceName))
	if err != nil {
		t.Fatalf("查询 nacos 实例列表失败: %v", err)
	}
	defer resp.Body.Close()
	var body struct {
		Code int `json:"code"`
		Data []struct {
			IP   string `json:"ip"`
			Port int    `json:"port"`
		} `json:"data"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("解析实例列表响应失败: %v", err)
	}
	out := make(map[string]bool, len(body.Data))
	for _, h := range body.Data {
		out[fmt.Sprintf("%s:%d", h.IP, h.Port)] = true
	}
	return out
}

// waitFor 轮询 cond 直至为真或超时。
func waitFor(cond func() bool, timeout time.Duration) bool {
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cond() {
			return true
		}
		time.Sleep(500 * time.Millisecond)
	}
	return false
}

func TestNacosRegisterAndDeregister(t *testing.T) {
	base := nacosHTTPBase(t)
	serviceName := "grpcx-itest-fake"
	const listenAddr = "127.0.0.1:19099"

	reg, err := newNacosRegistry(serviceName, listenAddr)
	if err != nil {
		t.Fatalf("创建 nacos registry 失败: %v", err)
	}
	if err := reg.register(); err != nil {
		t.Fatalf("注册实例失败: %v", err)
	}
	t.Cleanup(func() { _ = reg.deregister() })

	// 注册后实例应出现在列表中（注册为同步接口，但查询侧允许短暂延迟）
	want := fmt.Sprintf("%s:%d", reg.ip, reg.port)
	if !waitFor(func() bool { return listInstances(t, base, serviceName)[want] }, 10*time.Second) {
		t.Fatalf("注册后实例 %s 未出现在 nacos 实例列表: %v", want, listInstances(t, base, serviceName))
	}

	// 注销后实例应消失
	if err := reg.deregister(); err != nil {
		t.Fatalf("注销实例失败: %v", err)
	}
	if !waitFor(func() bool { return !listInstances(t, base, serviceName)[want] }, 10*time.Second) {
		t.Fatalf("注销后实例 %s 仍在 nacos 实例列表: %v", want, listInstances(t, base, serviceName))
	}
}
