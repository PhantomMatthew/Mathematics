package eventbus

// kafka_transport env 矩阵测试（纯配置解析，不连真实 Kafka）。

import (
	"os"
	"path/filepath"
	"testing"
)

func TestSecurityFromEnvDefaultPlaintext(t *testing.T) {
	sec, err := securityFromEnv()
	if err != nil {
		t.Fatalf("缺省不应报错: %v", err)
	}
	if sec.dialer() != nil || sec.transport() != nil {
		t.Fatal("零配置应返回 nil dialer/transport（plaintext 现状）")
	}
}

func TestSecurityFromEnvSASLMisconfig(t *testing.T) {
	t.Setenv("KAFKA_SASL_MECHANISM", "plain")
	// 缺凭据 → fail-closed 报错（不静默降级明文）
	if _, err := securityFromEnv(); err == nil {
		t.Fatal("SASL 缺 USER/PASS 应报错")
	}
	t.Setenv("KAFKA_SASL_USER", "u")
	if _, err := securityFromEnv(); err == nil {
		t.Fatal("SASL 缺 PASS 应报错")
	}
	t.Setenv("KAFKA_SASL_MECHANISM", "oauthbearer")
	t.Setenv("KAFKA_SASL_PASS", "p")
	if _, err := securityFromEnv(); err == nil {
		t.Fatal("未知 mechanism 应报错")
	}
}

func TestSecurityFromEnvSASLMechanisms(t *testing.T) {
	for _, mech := range []string{"plain", "scram-sha-256", "scram-sha-512"} {
		t.Run(mech, func(t *testing.T) {
			t.Setenv("KAFKA_SASL_MECHANISM", mech)
			t.Setenv("KAFKA_SASL_USER", "u")
			t.Setenv("KAFKA_SASL_PASS", "p")
			sec, err := securityFromEnv()
			if err != nil {
				t.Fatalf("%s 应构造成功: %v", mech, err)
			}
			if sec.dialer() == nil || sec.transport() == nil {
				t.Fatalf("%s 应生成 dialer/transport", mech)
			}
		})
	}
}

func TestSecurityFromEnvTLS(t *testing.T) {
	t.Run("tls 系统根证书", func(t *testing.T) {
		t.Setenv("KAFKA_TLS", "true")
		sec, err := securityFromEnv()
		if err != nil {
			t.Fatal(err)
		}
		if sec.tlsConfig == nil || sec.tlsConfig.RootCAs != nil {
			t.Fatal("KAFKA_TLS=true 应启用 TLS 且用系统根证书池")
		}
	})
	t.Run("ca 文件不可读", func(t *testing.T) {
		t.Setenv("KAFKA_TLS", "true")
		t.Setenv("KAFKA_TLS_CA_FILE", "/nonexistent/ca.pem")
		if _, err := securityFromEnv(); err == nil {
			t.Fatal("CA 文件不可读应报错")
		}
	})
	t.Run("ca 文件内容非法", func(t *testing.T) {
		bad := filepath.Join(t.TempDir(), "ca.pem")
		os.WriteFile(bad, []byte("not pem"), 0o600)
		t.Setenv("KAFKA_TLS", "true")
		t.Setenv("KAFKA_TLS_CA_FILE", bad)
		if _, err := securityFromEnv(); err == nil {
			t.Fatal("非法 PEM 应报错")
		}
	})
	t.Run("insecure skip verify", func(t *testing.T) {
		t.Setenv("KAFKA_TLS", "true")
		t.Setenv("KAFKA_TLS_INSECURE_SKIP_VERIFY", "TRUE")
		sec, err := securityFromEnv()
		if err != nil {
			t.Fatal(err)
		}
		if !sec.tlsConfig.InsecureSkipVerify {
			t.Fatal("应开启 InsecureSkipVerify")
		}
	})
}
