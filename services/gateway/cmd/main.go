// gateway：REST 边缘网关（openapi.yaml → 后端 gRPC 转译）。
//
// 监听 GATEWAY_ADDR（缺省 :9080）。上游地址经 *_SVC_ADDR 环境变量配置
// （缺省本地端口表：9101 mistake / 9102 review / 9103 practice / 9104 knowledge /
// 9105 user / 9106 stats / 9107 export / 9109 org；llmgateway 9100 是内部服务不暴露）。
// uploads 对象存储两种模式（OBJECT_STORAGE）：
//   - local（缺省）：网关自实现的 dev 存储，GATEWAY_UPLOAD_DIR（缺省 ./data/uploads）、
//     GATEWAY_PUBLIC_BASE（缺省 http://localhost:9080）
//   - s3：S3 兼容存储（S3_ENDPOINT/S3_BUCKET/S3_ACCESS_KEY/S3_SECRET_KEY/S3_USE_SSL，
//     可选 S3_PUBLIC_ENDPOINT），上传走预签名直传，读取由网关代理
package main

import (
	"context"
	"errors"
	"log"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/gateway/internal/server"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func main() {
	addr := env("GATEWAY_ADDR", ":9080")

	// 鉴权 fail-closed：仅 AUTH_DEV_MODE=true 允许 X-User-Id 回退（uploads/限流/头透传）；
	// 否则 JWT_SECRET 必配（≥32 字节且非已知 dev 值），不合规拒绝启动。
	// 网关持有与上游同一密钥：uploads 端点验签、限流桶键取验签后身份。
	devMode := auth.DevModeFromEnv()
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", devMode)
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}

	up, err := upstream.Dial(upstream.AddrsFromEnv())
	if err != nil {
		log.Fatalf("dial upstream: %v", err)
	}
	defer up.Close()

	store := &uploads.Store{
		Dir:        env("GATEWAY_UPLOAD_DIR", "./data/uploads"),
		PublicBase: env("GATEWAY_PUBLIC_BASE", "http://localhost:9080"),
	}

	// OBJECT_STORAGE=s3：S3 兼容存储。连不上/建桶失败直接 fatal——配了 s3 却静默降级
	// local 会改变数据落点语义（上传进桶 vs 落盘），属于运维配置错误应尽早暴露。
	var opts []server.Option
	opts = append(opts, server.WithAuth(authMgr, devMode))
	s3, err := storage.FromEnv()
	if err != nil {
		log.Fatalf("object storage config: %v", err)
	}
	if s3 != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		err := s3.EnsureBucket(ctx)
		cancel()
		if err != nil {
			log.Fatalf("ensure s3 bucket: %v", err)
		}
		opts = append(opts, server.WithS3(s3))
		log.Printf("object storage: s3 endpoint=%s bucket=%s", s3.PublicEndpoint(), s3.Bucket())
	}

	httpSrv := &http.Server{
		Addr:              addr,
		Handler:           server.New(up, store, opts...).Handler(),
		ReadHeaderTimeout: 10 * time.Second,
		// ReadTimeout 覆盖整个请求体读取：上传代理（local 存储模式 POST /uploads）
		// 请求体 ≤10MB，60s 对内网/弱网足够
		ReadTimeout: 60 * time.Second,
		// WriteTimeout 有意不写死：导出下载与 uploads 图片代理的响应体可能大且慢，
		// 硬超时会把正常长传输掐断；慢响应由上游 gRPC 超时与 IdleTimeout 兜底
		WriteTimeout: 0,
		IdleTimeout:  120 * time.Second,
	}

	go func() {
		sig := make(chan os.Signal, 1)
		signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
		<-sig
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = httpSrv.Shutdown(ctx)
	}()

	log.Printf("gateway listening on %s", addr)
	if err := httpSrv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatalf("serve: %v", err)
	}
}
