// Package storage 封装 S3 兼容对象存储（MinIO 等），供 gateway 与 export 共用。
//
// 环境变量驱动：
//   - OBJECT_STORAGE：local（缺省，本地盘现状）| s3
//   - OBJECT_STORAGE=s3 时必填 S3_ENDPOINT（如 localhost:59000）、S3_ACCESS_KEY、S3_SECRET_KEY；
//     可选 S3_BUCKET（缺省 mistakes-dev）、S3_USE_SSL（缺省 false）、
//     S3_PUBLIC_ENDPOINT（预签名/STS 响应对外暴露的 endpoint，容器内外域名不同时覆盖用，
//     缺省同 S3_ENDPOINT）、S3_BUCKET_LOOKUP（path|dns|auto，缺省 path；接 AWS/云厂商
//     标准域名时用 auto/dns）、S3_REGION（缺省 us-east-1；接 AWS 等按区域签名的服务时必填对应区域）
package storage

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"strings"
	"time"

	"github.com/minio/minio-go/v7"
	"github.com/minio/minio-go/v7/pkg/credentials"
)

// defaultBucket OBJECT_STORAGE=s3 且未配 S3_BUCKET 时的缺省桶名。
const defaultBucket = "mistakes-dev"

// defaultRegion 缺省区域（MinIO 缺省 us-east-1）：固定后 minio-go presign 前不再
// 发起 ?location= 网络查询，presign 为纯离线 HMAC 签名。
const defaultRegion = "us-east-1"

// S3 S3 兼容存储客户端。
type S3 struct {
	client *minio.Client
	bucket string
	// publicEndpoint 对外暴露的 endpoint（S3_PUBLIC_ENDPOINT 或 S3_ENDPOINT），
	// 供 gateway 拼 STS 响应的 endpoint 字段
	publicEndpoint string
	useSSL         bool
}

// FromEnv 按 OBJECT_STORAGE 构造客户端：非 s3 返回 (nil, nil)（调用方走 local 路径）；
// s3 但缺必填参数返回错误（配置错误应 fatal，不能静默降级）。
func FromEnv() (*S3, error) {
	if os.Getenv("OBJECT_STORAGE") != "s3" {
		return nil, nil
	}
	endpoint := os.Getenv("S3_ENDPOINT")
	accessKey := os.Getenv("S3_ACCESS_KEY")
	secretKey := os.Getenv("S3_SECRET_KEY")
	if endpoint == "" || accessKey == "" || secretKey == "" {
		return nil, errors.New("OBJECT_STORAGE=s3 要求 S3_ENDPOINT/S3_ACCESS_KEY/S3_SECRET_KEY 均已配置")
	}
	bucket := os.Getenv("S3_BUCKET")
	if bucket == "" {
		bucket = defaultBucket
	}
	useSSL := strings.EqualFold(os.Getenv("S3_USE_SSL"), "true")
	lookup, err := bucketLookupFromEnv()
	if err != nil {
		return nil, err
	}
	region := os.Getenv("S3_REGION")
	if region == "" {
		region = defaultRegion
	}
	s, err := newClient(endpoint, accessKey, secretKey, bucket, useSSL, lookup, region)
	if err != nil {
		return nil, err
	}
	if pub := os.Getenv("S3_PUBLIC_ENDPOINT"); pub != "" {
		s.publicEndpoint = pub
	}
	return s, nil
}

// bucketLookupFromEnv 解析 S3_BUCKET_LOOKUP：path（缺省，MinIO/IP 类 endpoint）|
// dns | auto（虚拟主机风格，AWS/云厂商标准域名场景）。
func bucketLookupFromEnv() (minio.BucketLookupType, error) {
	switch strings.ToLower(strings.TrimSpace(os.Getenv("S3_BUCKET_LOOKUP"))) {
	case "", "path":
		return minio.BucketLookupPath, nil
	case "dns":
		return minio.BucketLookupDNS, nil
	case "auto":
		return minio.BucketLookupAuto, nil
	}
	return 0, fmt.Errorf("未知 S3_BUCKET_LOOKUP %q（支持 path/dns/auto）", os.Getenv("S3_BUCKET_LOOKUP"))
}

// New 显式构造（endpoint 不含 scheme，如 localhost:59000）：
// path-style bucket lookup + 固定 us-east-1 region（MinIO 现状默认值）。
// 需要覆盖两者时用 FromEnv（S3_BUCKET_LOOKUP/S3_REGION）。
func New(endpoint, accessKey, secretKey, bucket string, useSSL bool) (*S3, error) {
	return newClient(endpoint, accessKey, secretKey, bucket, useSSL, minio.BucketLookupPath, defaultRegion)
}

func newClient(endpoint, accessKey, secretKey, bucket string, useSSL bool, lookup minio.BucketLookupType, region string) (*S3, error) {
	client, err := minio.New(endpoint, &minio.Options{
		Creds:  credentials.NewStaticV4(accessKey, secretKey, ""),
		Secure: useSSL,
		// IP/localhost 类 endpoint 显式用 path-style bucket lookup（minio-go 对非 AWS endpoint
		// 默认即 path-style，这里写死避免歧义；MinIO 默认也不支持 virtual-host 风格）。
		BucketLookup: lookup,
		// 固定 region：缺省 minio-go presign 前会发起 ?location= 网络查询，
		// 固定后 presign 纯离线 HMAC 签名
		Region: region,
	})
	if err != nil {
		return nil, fmt.Errorf("init s3 client: %w", err)
	}
	return &S3{client: client, bucket: bucket, publicEndpoint: endpoint, useSSL: useSSL}, nil
}

// Bucket 桶名。
func (s *S3) Bucket() string { return s.bucket }

// PublicEndpoint 对外 endpoint（含 scheme），供 STS 响应 endpoint 字段使用。
func (s *S3) PublicEndpoint() string {
	scheme := "http"
	if s.useSSL {
		scheme = "https"
	}
	return scheme + "://" + s.publicEndpoint
}

// EnsureBucket 桶不存在则创建（dev 便利，幂等）。
func (s *S3) EnsureBucket(ctx context.Context) error {
	exists, err := s.client.BucketExists(ctx, s.bucket)
	if err != nil {
		return fmt.Errorf("check bucket %s: %w", s.bucket, err)
	}
	if exists {
		return nil
	}
	if err := s.client.MakeBucket(ctx, s.bucket, minio.MakeBucketOptions{}); err != nil {
		return fmt.Errorf("create bucket %s: %w", s.bucket, err)
	}
	return nil
}

// PresignPut 生成 PUT 预签名 URL（离线 HMAC 签名，不访问网络）。
func (s *S3) PresignPut(ctx context.Context, objectKey string, ttl time.Duration) (string, error) {
	u, err := s.client.PresignedPutObject(ctx, s.bucket, objectKey, ttl)
	if err != nil {
		return "", fmt.Errorf("presign put %s: %w", objectKey, err)
	}
	return u.String(), nil
}

// PresignGet 生成 GET 预签名 URL（离线 HMAC 签名，不访问网络）。
func (s *S3) PresignGet(ctx context.Context, objectKey string, ttl time.Duration) (string, error) {
	u, err := s.client.PresignedGetObject(ctx, s.bucket, objectKey, ttl, nil)
	if err != nil {
		return "", fmt.Errorf("presign get %s: %w", objectKey, err)
	}
	return u.String(), nil
}

// PresignGetAs 生成 GET 预签名 URL，并以 response-content-type 覆盖响应类型
// （不信任直传时客户端声明的对象元数据）。
func (s *S3) PresignGetAs(ctx context.Context, objectKey string, ttl time.Duration, contentType string) (string, error) {
	q := url.Values{}
	q.Set("response-content-type", contentType)
	u, err := s.client.PresignedGetObject(ctx, s.bucket, objectKey, ttl, q)
	if err != nil {
		return "", fmt.Errorf("presign get %s: %w", objectKey, err)
	}
	return u.String(), nil
}

// Stat 返回对象大小与 Content-Type；不存在时错误可用 IsNotFound 判定。
func (s *S3) Stat(ctx context.Context, objectKey string) (int64, string, error) {
	info, err := s.client.StatObject(ctx, s.bucket, objectKey, minio.StatObjectOptions{})
	if err != nil {
		return 0, "", fmt.Errorf("stat %s: %w", objectKey, err)
	}
	return info.Size, info.ContentType, nil
}

// Head 读取对象前 n 字节（魔数校验用）。
func (s *S3) Head(ctx context.Context, objectKey string, n int64) ([]byte, error) {
	opts := minio.GetObjectOptions{}
	if err := opts.SetRange(0, n-1); err != nil {
		return nil, err
	}
	obj, err := s.client.GetObject(ctx, s.bucket, objectKey, opts)
	if err != nil {
		return nil, fmt.Errorf("get %s: %w", objectKey, err)
	}
	defer obj.Close()
	buf, err := io.ReadAll(io.LimitReader(obj, n))
	if err != nil {
		return nil, fmt.Errorf("read %s: %w", objectKey, err)
	}
	return buf, nil
}

// Put 上传对象（size 为 content 确切字节数）。
func (s *S3) Put(ctx context.Context, objectKey string, r io.Reader, size int64, contentType string) error {
	_, err := s.client.PutObject(ctx, s.bucket, objectKey, r, size, minio.PutObjectOptions{
		ContentType: contentType,
	})
	if err != nil {
		return fmt.Errorf("put %s: %w", objectKey, err)
	}
	return nil
}

// Delete 删除对象（export 产物过期清理等场景）；对象不存在不算错误
// （minio RemoveObject 语义：NoSuchKey 不报错，天然幂等）。
func (s *S3) Delete(ctx context.Context, objectKey string) error {
	if err := s.client.RemoveObject(ctx, s.bucket, objectKey, minio.RemoveObjectOptions{}); err != nil {
		return fmt.Errorf("delete %s: %w", objectKey, err)
	}
	return nil
}

// Get 拉取对象，返回内容流、大小与 Content-Type；对象不存在返回的错误可用 IsNotFound 判定。
func (s *S3) Get(ctx context.Context, objectKey string) (io.ReadCloser, int64, string, error) {
	obj, err := s.client.GetObject(ctx, s.bucket, objectKey, minio.GetObjectOptions{})
	if err != nil {
		return nil, 0, "", fmt.Errorf("get %s: %w", objectKey, err)
	}
	info, err := obj.Stat()
	if err != nil {
		_ = obj.Close()
		return nil, 0, "", fmt.Errorf("stat %s: %w", objectKey, err)
	}
	return obj, info.Size, info.ContentType, nil
}

// IsNotFound 判定 Get 返回的错误是否为对象不存在（NoSuchKey）。
func IsNotFound(err error) bool {
	var resp minio.ErrorResponse
	if errors.As(err, &resp) {
		return resp.Code == "NoSuchKey" || resp.Code == "NotFound"
	}
	return false
}
