// 服务间 gRPC 传输凭证配置点（ARCHITECTURE.md §11.2）。
// 缺省 plaintext（本地开发/同主机回环）；配置 env 后启用 TLS，无需改代码：
//
//	GRPC_TLS_CERT_FILE / GRPC_TLS_KEY_FILE  服务端证书（Serve 启用 TLS）
//	GRPC_TLS_CA_FILE                        客户端信任的 CA 束（Dial 启用 TLS）
//	GRPC_TLS_SERVER_NAME                    客户端校验的服务名覆盖（SNI/证书 CN 不一致时）
//
// 客户端与服务端独立判定：只配服务端 = 服务端 TLS 监听但客户端未配 CA 会握手失败，
// 部署时两侧须同时切换（滚动发布先开双栈或先切客户端）。
package grpcx

import (
	"crypto/tls"
	"crypto/x509"
	"fmt"
	"os"
	"time"

	"go.opentelemetry.io/contrib/instrumentation/google.golang.org/grpc/otelgrpc"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/keepalive"
)

// ClientCredentials 客户端传输凭证：GRPC_TLS_CA_FILE 未配置时回退 plaintext。
func ClientCredentials() (credentials.TransportCredentials, error) {
	caFile := os.Getenv("GRPC_TLS_CA_FILE")
	if caFile == "" {
		return insecure.NewCredentials(), nil
	}
	pem, err := os.ReadFile(caFile)
	if err != nil {
		return nil, fmt.Errorf("read GRPC_TLS_CA_FILE: %w", err)
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(pem) {
		return nil, fmt.Errorf("GRPC_TLS_CA_FILE %s 不含有效 PEM 证书", caFile)
	}
	return credentials.NewTLS(&tls.Config{
		RootCAs:    pool,
		ServerName: os.Getenv("GRPC_TLS_SERVER_NAME"),
		MinVersion: tls.VersionTLS12,
	}), nil
}

// Dial 服务间统一拨号入口：传输凭证由 ClientCredentials 按 env 决定。
// 内置 keepalive（30s ping，L4 断链/NAT 超时感知）与 otelgrpc client stats
// handler（服务间调用的 trace 传播，未装时调用链在边界处断链）。
func Dial(addr string) (*grpc.ClientConn, error) {
	creds, err := ClientCredentials()
	if err != nil {
		return nil, err
	}
	return grpc.NewClient(addr,
		grpc.WithTransportCredentials(creds),
		grpc.WithStatsHandler(otelgrpc.NewClientHandler()),
		grpc.WithKeepaliveParams(keepalive.ClientParameters{
			Time:                30 * time.Second, // 无活动 30s 发 ping
			Timeout:             10 * time.Second, // ping ack 超时即断链重连
			PermitWithoutStream: true,             // 空闲连接也保活（服务间多为低频调用）
		}),
	)
}

// serverCredentials 服务端传输凭证：GRPC_TLS_CERT_FILE/KEY_FILE 均配置时启用 TLS，
// 否则 nil（plaintext）。仅配其一视为误配，返回 error 拒绝启动（fail-closed）。
func serverCredentials() (credentials.TransportCredentials, error) {
	certFile, keyFile := os.Getenv("GRPC_TLS_CERT_FILE"), os.Getenv("GRPC_TLS_KEY_FILE")
	if certFile == "" && keyFile == "" {
		return nil, nil
	}
	if certFile == "" || keyFile == "" {
		return nil, fmt.Errorf("GRPC_TLS_CERT_FILE 与 GRPC_TLS_KEY_FILE 必须同时配置")
	}
	cert, err := tls.LoadX509KeyPair(certFile, keyFile)
	if err != nil {
		return nil, fmt.Errorf("load GRPC_TLS keypair: %w", err)
	}
	return credentials.NewTLS(&tls.Config{
		Certificates: []tls.Certificate{cert},
		MinVersion:   tls.VersionTLS12,
	}), nil
}
