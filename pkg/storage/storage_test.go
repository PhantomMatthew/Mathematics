package storage

// 单测全部离线：FromEnv 走环境矩阵；presign 用假 endpoint + 假密钥，
// 纯 HMAC 签名不访问网络。

import (
	"context"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/minio/minio-go/v7"
)

func TestFromEnvMatrix(t *testing.T) {
	t.Run("缺省 local 返回 nil", func(t *testing.T) {
		s, err := FromEnv()
		if err != nil || s != nil {
			t.Fatalf("local 应返回 (nil, nil), got (%v, %v)", s, err)
		}
	})

	t.Run("显式 local 返回 nil", func(t *testing.T) {
		t.Setenv("OBJECT_STORAGE", "local")
		s, err := FromEnv()
		if err != nil || s != nil {
			t.Fatalf("local 应返回 (nil, nil), got (%v, %v)", s, err)
		}
	})

	t.Run("s3 缺参数报错", func(t *testing.T) {
		t.Setenv("OBJECT_STORAGE", "s3")
		if _, err := FromEnv(); err == nil {
			t.Fatal("缺 S3_ENDPOINT/密钥应报错")
		}
		t.Setenv("S3_ENDPOINT", "localhost:59000")
		if _, err := FromEnv(); err == nil {
			t.Fatal("缺密钥应报错")
		}
		t.Setenv("S3_ACCESS_KEY", "ak")
		if _, err := FromEnv(); err == nil {
			t.Fatal("缺 S3_SECRET_KEY 应报错")
		}
	})

	t.Run("s3 完整配置", func(t *testing.T) {
		t.Setenv("OBJECT_STORAGE", "s3")
		t.Setenv("S3_ENDPOINT", "localhost:59000")
		t.Setenv("S3_ACCESS_KEY", "ak")
		t.Setenv("S3_SECRET_KEY", "sk")
		s, err := FromEnv()
		if err != nil {
			t.Fatalf("FromEnv: %v", err)
		}
		if s.Bucket() != defaultBucket {
			t.Fatalf("缺省 bucket = %q, want %q", s.Bucket(), defaultBucket)
		}
		if s.PublicEndpoint() != "http://localhost:59000" {
			t.Fatalf("PublicEndpoint = %q", s.PublicEndpoint())
		}
	})

	t.Run("bucket/ssl/public endpoint 覆盖", func(t *testing.T) {
		t.Setenv("OBJECT_STORAGE", "s3")
		t.Setenv("S3_ENDPOINT", "minio:9000")
		t.Setenv("S3_ACCESS_KEY", "ak")
		t.Setenv("S3_SECRET_KEY", "sk")
		t.Setenv("S3_BUCKET", "my-bucket")
		t.Setenv("S3_USE_SSL", "true")
		t.Setenv("S3_PUBLIC_ENDPOINT", "minio.example.com")
		s, err := FromEnv()
		if err != nil {
			t.Fatalf("FromEnv: %v", err)
		}
		if s.Bucket() != "my-bucket" {
			t.Fatalf("bucket = %q", s.Bucket())
		}
		if s.PublicEndpoint() != "https://minio.example.com" {
			t.Fatalf("PublicEndpoint = %q", s.PublicEndpoint())
		}
	})
}

// fakeS3 假 endpoint + 假密钥实例（presign 纯离线签名）。
func fakeS3(t *testing.T) *S3 {
	t.Helper()
	s, err := New("localhost:59000", "test-ak", "test-sk", "mistakes-dev", false)
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	return s
}

func TestPresignPut(t *testing.T) {
	s := fakeS3(t)
	raw, err := s.PresignPut(context.Background(), "u1/2026-10/abc.jpg", 15*time.Minute)
	if err != nil {
		t.Fatalf("PresignPut: %v", err)
	}
	if !strings.HasPrefix(raw, "http://localhost:59000/mistakes-dev/u1/2026-10/abc.jpg?") {
		t.Fatalf("path-style URL 应含 bucket/key: %s", raw)
	}
	q, err := url.Parse(raw)
	if err != nil {
		t.Fatalf("parse url: %v", err)
	}
	params := q.Query()
	if params.Get("X-Amz-Signature") == "" {
		t.Fatalf("缺 X-Amz-Signature: %s", raw)
	}
	if params.Get("X-Amz-Expires") != "900" { // 15min
		t.Fatalf("X-Amz-Expires = %q, want 900", params.Get("X-Amz-Expires"))
	}
	if !strings.Contains(params.Get("X-Amz-Credential"), "test-ak") {
		t.Fatalf("credential 应含 access key: %s", raw)
	}
}

func TestPresignGet(t *testing.T) {
	s := fakeS3(t)
	raw, err := s.PresignGet(context.Background(), "exports/job-1.pdf", time.Hour)
	if err != nil {
		t.Fatalf("PresignGet: %v", err)
	}
	if !strings.HasPrefix(raw, "http://localhost:59000/mistakes-dev/exports/job-1.pdf?") {
		t.Fatalf("URL 应含 bucket/key: %s", raw)
	}
	q, _ := url.Parse(raw)
	if q.Query().Get("X-Amz-Signature") == "" {
		t.Fatalf("缺 X-Amz-Signature: %s", raw)
	}
	if q.Query().Get("X-Amz-Expires") != "3600" { // 1h
		t.Fatalf("X-Amz-Expires = %q, want 3600", q.Query().Get("X-Amz-Expires"))
	}
}

func TestBucketLookupFromEnv(t *testing.T) {
	cases := map[string]minio.BucketLookupType{
		"":     minio.BucketLookupPath, // 缺省保持现状
		"path": minio.BucketLookupPath,
		"dns":  minio.BucketLookupDNS,
		"auto": minio.BucketLookupAuto,
		"PATH": minio.BucketLookupPath, // 大小写不敏感
	}
	for v, want := range cases {
		t.Setenv("S3_BUCKET_LOOKUP", v)
		got, err := bucketLookupFromEnv()
		if err != nil || got != want {
			t.Fatalf("S3_BUCKET_LOOKUP=%q: got %v err %v, want %v", v, got, err, want)
		}
	}
	t.Setenv("S3_BUCKET_LOOKUP", "bogus")
	if _, err := bucketLookupFromEnv(); err == nil {
		t.Fatal("未知取值应报错")
	}
}

// S3_REGION 覆盖：region 参与 presign 的 credential scope（离线可验证）。
func TestRegionOverride(t *testing.T) {
	t.Setenv("OBJECT_STORAGE", "s3")
	t.Setenv("S3_ENDPOINT", "localhost:59000")
	t.Setenv("S3_ACCESS_KEY", "ak")
	t.Setenv("S3_SECRET_KEY", "sk")
	t.Setenv("S3_REGION", "cn-north-1")
	s, err := FromEnv()
	if err != nil {
		t.Fatal(err)
	}
	raw, err := s.PresignGet(context.Background(), "k", time.Minute)
	if err != nil {
		t.Fatal(err)
	}
	q, _ := url.Parse(raw)
	if !strings.Contains(q.Query().Get("X-Amz-Credential"), "cn-north-1") {
		t.Fatalf("credential scope 应含自定义 region: %s", raw)
	}
}

func TestAvatarKey(t *testing.T) {
	uid := "018f3c2a-0000-7000-8000-000000000001"
	key, err := NewAvatarKey(uid, "PNG")
	if err != nil || ValidateAvatarKey(uid, key) != nil {
		t.Fatalf("生成的 key 应合法: %q %v", key, err)
	}
	if _, err := NewAvatarKey(uid, "heic"); err == nil {
		t.Fatal("heic 不在头像白名单")
	}
	other := "018f3c2a-0000-7000-8000-000000000002"
	for _, bad := range []string{
		"avatars/" + other + "/018f3c2a-0000-7000-8000-0000000000aa.png",
		"avatars/" + uid + "/../" + other + "/018f3c2a-0000-7000-8000-0000000000aa.png",
		"avatars/" + uid + "/018f3c2a-0000-7000-8000-0000000000aa.gif",
		"avatars/" + uid + "/x.png",
		uid + "/2026-01/018f3c2a-0000-7000-8000-0000000000aa.png",
		"",
	} {
		if ValidateAvatarKey(uid, bad) == nil {
			t.Fatalf("应拒绝 %q", bad)
		}
	}
	if !SniffAvatar("a.png", []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n'}) || SniffAvatar("a.png", []byte("<html>")) {
		t.Fatal("png 魔数判定错误")
	}
	if !SniffAvatar("a.webp", []byte("RIFF\x00\x00\x00\x00WEBP")) || SniffAvatar("a.jpg", []byte("RIFF")) {
		t.Fatal("webp/jpg 魔数判定错误")
	}
}
