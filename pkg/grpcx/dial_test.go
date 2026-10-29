package grpcx

// TLS 配置点测试：缺省 plaintext、误配 fail-closed、自签证书端到端握手。

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
)

func TestClientCredentialsDefaultPlaintext(t *testing.T) {
	// 未配置 GRPC_TLS_CA_FILE → insecure（本地开发语义不变）
	creds, err := ClientCredentials()
	if err != nil {
		t.Fatal(err)
	}
	if creds.Info().SecurityProtocol != "insecure" {
		t.Fatalf("缺省应 plaintext, got %s", creds.Info().SecurityProtocol)
	}
}

func TestServerCredentialsMisconfigFailsClosed(t *testing.T) {
	// 仅配其一 → error（拒绝启动），静默降级 plaintext 会造成「以为加密实际明文」
	t.Setenv("GRPC_TLS_CERT_FILE", "/nonexistent/cert.pem")
	t.Setenv("GRPC_TLS_KEY_FILE", "")
	if _, err := serverCredentials(); err == nil {
		t.Error("仅配 CERT_FILE 应报错")
	}
	t.Setenv("GRPC_TLS_CERT_FILE", "")
	t.Setenv("GRPC_TLS_KEY_FILE", "/nonexistent/key.pem")
	if _, err := serverCredentials(); err == nil {
		t.Error("仅配 KEY_FILE 应报错")
	}
	// 路径存在但内容非法
	bad := filepath.Join(t.TempDir(), "bad.pem")
	os.WriteFile(bad, []byte("not a pem"), 0o600)
	t.Setenv("GRPC_TLS_CERT_FILE", bad)
	t.Setenv("GRPC_TLS_KEY_FILE", bad)
	if _, err := serverCredentials(); err == nil {
		t.Error("非法证书内容应报错")
	}
}

// 生成自签证书（CN=localhost，1 小时有效），返回 cert/key/CA 文件路径。
func writeSelfSignedCert(t *testing.T) (certFile, keyFile, caFile string) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: "localhost"},
		NotBefore:             time.Now().Add(-time.Minute),
		NotAfter:              time.Now().Add(time.Hour),
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:              []string{"localhost"},
		BasicConstraintsValid: true,
		IsCA:                  true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	certFile = filepath.Join(dir, "cert.pem")
	keyFile = filepath.Join(dir, "key.pem")
	caFile = filepath.Join(dir, "ca.pem")
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	if err := os.WriteFile(certFile, certPEM, 0o600); err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(keyFile, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER}), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(caFile, certPEM, 0o600); err != nil {
		t.Fatal(err)
	}
	return certFile, keyFile, caFile
}

// 端到端：serverCredentials + ClientCredentials 走完真实 TLS 握手。
func TestTLSRoundTrip(t *testing.T) {
	certFile, keyFile, caFile := writeSelfSignedCert(t)
	t.Setenv("GRPC_TLS_CERT_FILE", certFile)
	t.Setenv("GRPC_TLS_KEY_FILE", keyFile)
	t.Setenv("GRPC_TLS_CA_FILE", caFile)
	t.Setenv("GRPC_TLS_SERVER_NAME", "localhost")

	sc, err := serverCredentials()
	if err != nil {
		t.Fatalf("serverCredentials: %v", err)
	}
	if sc == nil {
		t.Fatal("配置完整时应启用 TLS")
	}
	lis, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	gs := grpc.NewServer(grpc.Creds(sc))
	// 无注册服务：握手成功后调任何方法会得 Unimplemented，足以区分「握手失败」
	go gs.Serve(lis)
	defer gs.Stop()

	conn, err := Dial(lis.Addr().String())
	if err != nil {
		t.Fatalf("Dial: %v", err)
	}
	defer conn.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	err = conn.Invoke(ctx, "/x.Y/Z", nil, nil)
	if err == nil || err.Error() == "" {
		t.Fatal("未注册方法应返回错误")
	}
	// 握手失败会报 Unavailable + tls 字样；走到 Unimplemented 说明 TLS 通道已建立
	if got := err.Error(); !strings.Contains(got, "Unimplemented") {
		t.Fatalf("应走到 Unimplemented（TLS 握手成功），got: %v", err)
	}

	// 对端不配 TLS 时客户端 TLS 拨号必须失败（防静默明文）
	lis2, _ := net.Listen("tcp", "127.0.0.1:0")
	gs2 := grpc.NewServer(grpc.Creds(insecure.NewCredentials()))
	go gs2.Serve(lis2)
	defer gs2.Stop()
	conn2, err := Dial(lis2.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn2.Close()
	ctx2, cancel2 := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel2()
	if err := conn2.Invoke(ctx2, "/x.Y/Z", nil, nil); err == nil || strings.Contains(err.Error(), "Unimplemented") {
		t.Fatalf("TLS 客户端连明文服务端应握手失败，got: %v", err)
	}
}
