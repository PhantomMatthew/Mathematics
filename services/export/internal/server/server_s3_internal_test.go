package server

// resolveDownloadURL 单测：假密钥实例，presign 纯离线 HMAC 签名，不连网络。

import (
	"context"
	"strings"
	"testing"

	"github.com/phantommatthew/mathematics/pkg/storage"
)

func testS3(t *testing.T) *storage.S3 {
	t.Helper()
	s3, err := storage.New("localhost:59000", "test-ak", "test-sk", "mistakes-dev", false)
	if err != nil {
		t.Fatalf("storage.New: %v", err)
	}
	return s3
}

func TestResolveDownloadURL(t *testing.T) {
	s := NewExportServer(nil, WithS3(testS3(t)))

	// s3:// 标记 → 预签名 URL：path-style 含 bucket 与 exports/ 前缀、签名、1h 过期
	got := s.resolveDownloadURL(context.Background(), "s3://mistakes-dev/exports/job-1.pdf")
	if !strings.HasPrefix(got, "http://localhost:59000/mistakes-dev/exports/job-1.pdf?") {
		t.Fatalf("预签名 URL 应含 bucket 与 exports/ 前缀: %s", got)
	}
	if !strings.Contains(got, "X-Amz-Signature=") {
		t.Fatalf("缺 X-Amz-Signature: %s", got)
	}
	if !strings.Contains(got, "X-Amz-Expires=3600") {
		t.Fatalf("应为 1h 过期（X-Amz-Expires=3600）: %s", got)
	}

	// local 路径（非 s3:// 标记）原样返回
	if got := s.resolveDownloadURL(context.Background(), "/data/export-output/job-1.pdf"); got != "/data/export-output/job-1.pdf" {
		t.Fatalf("local 路径应原样返回, got %s", got)
	}
	// 桶不匹配（异构/历史数据）原样返回
	if got := s.resolveDownloadURL(context.Background(), "s3://other-bucket/exports/job-1.pdf"); got != "s3://other-bucket/exports/job-1.pdf" {
		t.Fatalf("桶不匹配应原样返回, got %s", got)
	}
	// 空值原样返回
	if got := s.resolveDownloadURL(context.Background(), ""); got != "" {
		t.Fatalf("空值应原样返回, got %q", got)
	}
}
