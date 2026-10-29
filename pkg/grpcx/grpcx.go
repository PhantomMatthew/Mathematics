// Package grpcx 提供各服务统一的 gRPC 启动引导。
package grpcx

import (
	"context"
	"errors"
	"log"
	"net"
	"os"
	"os/signal"
	"runtime/debug"
	"syscall"
	"time"

	"go.opentelemetry.io/contrib/instrumentation/google.golang.org/grpc/otelgrpc"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/phantommatthew/mathematics/pkg/telemetry"
)

// serveConfig 为 Serve 的运行配置，由 ServeOption 逐项装配。
type serveConfig struct {
	serviceName  string // OTel service.name 与 Nacos 注册名
	nacosEnabled bool   // 是否向 Nacos 注册（仍需 NACOS_ADDR 环境变量）
	// streamInterceptors streaming RPC 拦截器（鉴权等），Recovery 自动置于最外层。
	// 当前服务均为 unary，此为未来 streaming 的防绕过占位入口。
	streamInterceptors []grpc.StreamServerInterceptor
}

// ServeOption 为 ServeWithOptions 的可选配置项。
type ServeOption func(*serveConfig)

// WithServiceName 设置服务名：用于 OTel resource 的 service.name 及 Nacos 注册名。
func WithServiceName(name string) ServeOption {
	return func(c *serveConfig) { c.serviceName = name }
}

// WithStreamInterceptors 追加 streaming 拦截器（如鉴权），Recovery 自动在其外层。
// 占位防未来 streaming RPC 绕过 unary 拦截器链（ unary 拦截器对 stream 不生效）。
func WithStreamInterceptors(interceptors ...grpc.StreamServerInterceptor) ServeOption {
	return func(c *serveConfig) { c.streamInterceptors = append(c.streamInterceptors, interceptors...) }
}

// WithNacos 启用 Nacos 服务注册。仅在配置了 NACOS_ADDR 环境变量（host:port）
// 时真正生效；未配置则完全跳过（本地开发现状）。注册为临时实例（ephemeral），
// 健康检查依赖 Nacos 客户端自带心跳。
func WithNacos() ServeOption {
	return func(c *serveConfig) { c.nacosEnabled = true }
}

// defaultConfig 供旧签名 Serve 使用：服务名取 OTEL_SERVICE_NAME，
// 配置了 NACOS_ADDR 且服务名非空时自动启用注册（零改动的 compose 部署路径）。
func defaultConfig() serveConfig {
	name := os.Getenv("OTEL_SERVICE_NAME")
	return serveConfig{
		serviceName:  name,
		nacosEnabled: os.Getenv("NACOS_ADDR") != "" && name != "",
	}
}

// Serve 启动 gRPC 服务并阻塞，直至收到 SIGINT/SIGTERM 优雅退出或监听失败。
// register 中完成各服务的 Server 注册；interceptors 依次包裹所有 unary RPC，
// Recovery 由 Serve 自动置于最外层（鉴权等在其后）。
//
// 已内置能力（均无需 main 改动）：
//   - OTel tracing：otelgrpc stats handler 自动装配，span 名取 gRPC full method，
//     拦截器（如鉴权）拒绝的调用也有 span；OTEL_EXPORTER_OTLP_ENDPOINT 未配置时为零成本 noop。
//   - streaming 链：StreamRecoveryInterceptor 自动装配（业务拦截器经
//     WithStreamInterceptors 追加），防未来 streaming RPC 绕过 unary 拦截器链。
//   - 优雅退出超时升级：GracefulStop 超过 10s 未结束自动升级为 Stop()。
//   - Nacos 服务注册：NACOS_ADDR 与 OTEL_SERVICE_NAME 均配置时自动注册/优雅注销；
//     显式控制请改用 ServeWithOptions。
func Serve(addr string, register func(*grpc.Server), interceptors ...grpc.UnaryServerInterceptor) {
	serve(addr, register, defaultConfig(), interceptors)
}

// ServeWithOptions 与 Serve 相同，但支持 ServeOption 显式配置服务名与 Nacos 注册。
// 拦截器改为显式切片，以保持与旧 Serve 的 variadic 签名兼容。
func ServeWithOptions(addr string, register func(*grpc.Server), interceptors []grpc.UnaryServerInterceptor, opts ...ServeOption) {
	cfg := defaultConfig()
	for _, opt := range opts {
		opt(&cfg)
	}
	serve(addr, register, cfg, interceptors)
}

func serve(addr string, register func(*grpc.Server), cfg serveConfig, interceptors []grpc.UnaryServerInterceptor) {
	lis, err := net.Listen("tcp", addr)
	if err != nil {
		log.Fatalf("listen %s: %v", addr, err)
	}

	// OTel 初始化；未配置导出端点时为 noop Shutdown。
	ctx := context.Background()
	shutdown, err := telemetry.Init(ctx, cfg.serviceName)
	if err != nil {
		log.Fatalf("telemetry init: %v", err)
	}
	defer func() {
		sctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if err := shutdown(sctx); err != nil {
			log.Printf("telemetry shutdown: %v", err)
		}
	}()

	// Nacos 注册（可选）：监听成功后注册实例，退出时注销。
	var registry *nacosRegistry
	if cfg.nacosEnabled && os.Getenv("NACOS_ADDR") != "" {
		registry, err = newNacosRegistry(cfg.serviceName, addr)
		if err != nil {
			log.Printf("nacos 初始化失败，跳过服务注册: %v", err)
		} else if err := registry.register(); err != nil {
			log.Printf("nacos 注册失败，跳过服务注册: %v", err)
			registry = nil
		} else {
			log.Printf("nacos 已注册 service=%s addr=%s:%d", cfg.serviceName, registry.ip, registry.port)
		}
	}

	chain := append([]grpc.UnaryServerInterceptor{UnaryRecoveryInterceptor()}, interceptors...)
	// streaming 链：Recovery 最外层 + 可选业务拦截器（鉴权等占位入口，防未来
	// streaming RPC 绕过 unary 链——grpc.ChainUnaryInterceptor 对 stream 不生效）
	streamChain := append([]grpc.StreamServerInterceptor{StreamRecoveryInterceptor()}, cfg.streamInterceptors...)
	serverOpts := []grpc.ServerOption{
		grpc.StatsHandler(otelgrpc.NewServerHandler()),
		grpc.ChainUnaryInterceptor(chain...),
		grpc.ChainStreamInterceptor(streamChain...),
	}
	// 传输凭证：GRPC_TLS_CERT_FILE/KEY_FILE 配置时启用 TLS（仅配其一拒绝启动，fail-closed）
	creds, err := serverCredentials()
	if err != nil {
		log.Fatalf("tls config: %v", err)
	}
	if creds != nil {
		serverOpts = append(serverOpts, grpc.Creds(creds))
		log.Printf("gRPC TLS 已启用（GRPC_TLS_CERT_FILE）")
	}
	gs := grpc.NewServer(serverOpts...)
	register(gs)

	// 信号驱动优雅退出：先注销 Nacos 实例再 GracefulStop；
	// GracefulStop 等 in-flight RPC 最多 gracefulStopTimeout，超时升级为 Stop()
	// 强制断连（防个别挂死 RPC 把退出拖进编排器的 kill 宽限期之外）。
	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	defer signal.Stop(sigCh)
	go func() {
		sig := <-sigCh
		log.Printf("收到信号 %v，开始优雅退出", sig)
		if registry != nil {
			if err := registry.deregister(); err != nil {
				log.Printf("nacos 注销失败: %v", err)
			} else {
				log.Printf("nacos 已注销 service=%s", cfg.serviceName)
			}
		}
		stopped := make(chan struct{})
		go func() {
			gs.GracefulStop()
			close(stopped)
		}()
		select {
		case <-stopped:
		case <-time.After(gracefulStopTimeout):
			log.Printf("优雅退出超时（%v），升级为强制 Stop", gracefulStopTimeout)
			gs.Stop() // Stop 后 GracefulStop 随之返回
			<-stopped
		}
	}()

	log.Printf("listening on %s", addr)
	if err := gs.Serve(lis); err != nil && !errors.Is(err, grpc.ErrServerStopped) {
		log.Fatalf("grpc serve %s: %v", addr, err)
	}
}

// UnaryRecoveryInterceptor panic 恢复拦截器：handler panic 不拖垮服务，
// 记录带 gRPC method 的堆栈日志，对客户端只返回不含 panic 详情的 Internal。
func UnaryRecoveryInterceptor() grpc.UnaryServerInterceptor {
	return func(ctx context.Context, req any, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (resp any, err error) {
		defer func() {
			if r := recover(); r != nil {
				log.Printf("panic in %s: %v\n%s", info.FullMethod, r, debug.Stack())
				err = status.Error(codes.Internal, "internal error")
			}
		}()
		return handler(ctx, req)
	}
}

// gracefulStopTimeout 优雅退出等待 in-flight RPC 的上限，超时升级为 Stop()。
const gracefulStopTimeout = 10 * time.Second

// StreamRecoveryInterceptor streaming 版 panic 恢复拦截器（语义同 Unary 版）。
// Serve 自动装配为 streaming 链最外层。
func StreamRecoveryInterceptor() grpc.StreamServerInterceptor {
	return func(srv any, ss grpc.ServerStream, info *grpc.StreamServerInfo, handler grpc.StreamHandler) (err error) {
		defer func() {
			if r := recover(); r != nil {
				log.Printf("panic in stream %s: %v\n%s", info.FullMethod, r, debug.Stack())
				err = status.Error(codes.Internal, "internal error")
			}
		}()
		return handler(srv, ss)
	}
}
