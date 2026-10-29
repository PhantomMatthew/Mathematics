// Kafka 传输层安全配置（toB 私有化硬阻断项），全部 env 驱动、零代码切换。
// 全部缺省 = plaintext 无认证（本地开发现状，行为不变）：
//
//	KAFKA_SASL_MECHANISM            plain | scram-sha-256 | scram-sha-512（空 = 不启用 SASL）
//	KAFKA_SASL_USER / KAFKA_SASL_PASS  SASL 凭据；启用 SASL 时缺一视为误配，构造失败（fail-closed）
//	KAFKA_TLS                       true 启用 TLS（系统根证书池）
//	KAFKA_TLS_CA_FILE               自签/私有 CA 的 PEM 路径（可选，KAFKA_TLS=true 时生效）
//	KAFKA_TLS_INSECURE_SKIP_VERIFY  true 跳过证书校验（仅限联调排障，严禁生产）
//
// Writer / Reader / EnsureTopics 共用同一份配置。SASL（尤其 plain）生产上应搭配 TLS，
// 但协议允许 SASL_PLAINTEXT，这里不做强制组合校验，由部署方负责。
package eventbus

import (
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/segmentio/kafka-go"
	"github.com/segmentio/kafka-go/sasl"
	"github.com/segmentio/kafka-go/sasl/plain"
	"github.com/segmentio/kafka-go/sasl/scram"
)

// kafkaSecurity 一份解析好的 SASL/TLS 配置；均为 nil 表示 plaintext 现状。
type kafkaSecurity struct {
	tlsConfig *tls.Config
	saslMech  sasl.Mechanism
}

// securityFromEnv 解析 env；未做任何配置返回零值（nil,nil 语义），
// 误配（如 SASL 缺凭据、CA 文件不可读、未知 mechanism）返回 error。
func securityFromEnv() (kafkaSecurity, error) {
	var sec kafkaSecurity

	mech := strings.ToLower(strings.TrimSpace(os.Getenv("KAFKA_SASL_MECHANISM")))
	if mech != "" {
		user, pass := os.Getenv("KAFKA_SASL_USER"), os.Getenv("KAFKA_SASL_PASS")
		if user == "" || pass == "" {
			return sec, errors.New("KAFKA_SASL_MECHANISM 已启用但 KAFKA_SASL_USER/KAFKA_SASL_PASS 未配置齐全")
		}
		var err error
		switch mech {
		case "plain":
			sec.saslMech = plain.Mechanism{Username: user, Password: pass}
		case "scram-sha-256":
			sec.saslMech, err = scram.Mechanism(scram.SHA256, user, pass)
		case "scram-sha-512":
			sec.saslMech, err = scram.Mechanism(scram.SHA512, user, pass)
		default:
			return sec, fmt.Errorf("未知 KAFKA_SASL_MECHANISM %q（支持 plain/scram-sha-256/scram-sha-512）", mech)
		}
		if err != nil {
			return sec, fmt.Errorf("构造 SASL mechanism: %w", err)
		}
	}

	if strings.EqualFold(os.Getenv("KAFKA_TLS"), "true") {
		tc := &tls.Config{MinVersion: tls.VersionTLS12}
		if caFile := os.Getenv("KAFKA_TLS_CA_FILE"); caFile != "" {
			pem, err := os.ReadFile(caFile)
			if err != nil {
				return sec, fmt.Errorf("read KAFKA_TLS_CA_FILE: %w", err)
			}
			pool := x509.NewCertPool()
			if !pool.AppendCertsFromPEM(pem) {
				return sec, fmt.Errorf("KAFKA_TLS_CA_FILE %s 不含有效 PEM 证书", caFile)
			}
			tc.RootCAs = pool
		}
		if strings.EqualFold(os.Getenv("KAFKA_TLS_INSECURE_SKIP_VERIFY"), "true") {
			tc.InsecureSkipVerify = true //nolint:gosec // 显式 env 开启的联调开关，注释已警示
		}
		sec.tlsConfig = tc
	}
	return sec, nil
}

// dialer 供 Reader 使用；零配置返回 nil（kafka-go 默认 dialer，plaintext）。
func (s kafkaSecurity) dialer() *kafka.Dialer {
	if s.tlsConfig == nil && s.saslMech == nil {
		return nil
	}
	return &kafka.Dialer{
		Timeout:       10 * time.Second,
		TLS:           s.tlsConfig,
		SASLMechanism: s.saslMech,
	}
}

// transport 供 Writer / kafka.Client 使用；零配置返回 nil（kafka-go 默认 transport）。
func (s kafkaSecurity) transport() *kafka.Transport {
	if s.tlsConfig == nil && s.saslMech == nil {
		return nil
	}
	return &kafka.Transport{
		TLS:  s.tlsConfig,
		SASL: s.saslMech,
	}
}
