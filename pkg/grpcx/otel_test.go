// OTel 单元测试：验证 otelgrpc stats handler 为每个 RPC 产生 span，
// span 名为 gRPC full method，且鉴权拦截器拒绝的调用同样有 span。
package grpcx_test

import (
	"context"
	"net"
	"testing"

	"go.opentelemetry.io/contrib/instrumentation/google.golang.org/grpc/otelgrpc"
	"go.opentelemetry.io/otel"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/sdk/trace/tracetest"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/status"
	"google.golang.org/grpc/test/bufconn"
	"google.golang.org/protobuf/types/known/emptypb"
)

const testFullMethod = "/test.v1.Greeter/SayHello"

// testSpanName 为 otelgrpc 产生的 span 名：gRPC full method 去掉前导斜杠。
const testSpanName = "test.v1.Greeter/SayHello"

// testServiceDesc 最小测试服务：handler 固定返回空响应。
var testServiceDesc = grpc.ServiceDesc{
	ServiceName: "test.v1.Greeter",
	HandlerType: (*any)(nil),
	Methods: []grpc.MethodDesc{{
		MethodName: "SayHello",
		Handler: func(srv any, ctx context.Context, dec func(any) error, interceptor grpc.UnaryServerInterceptor) (any, error) {
			req := new(emptypb.Empty)
			if err := dec(req); err != nil {
				return nil, err
			}
			if interceptor == nil {
				return new(emptypb.Empty), nil
			}
			info := &grpc.UnaryServerInfo{Server: srv, FullMethod: testFullMethod}
			handler := func(context.Context, any) (any, error) { return new(emptypb.Empty), nil }
			return interceptor(ctx, req, info, handler)
		},
	}},
	Streams: []grpc.StreamDesc{},
}

func TestOTelSpanForRejectedRPC(t *testing.T) {
	sr := tracetest.NewSpanRecorder()
	tp := sdktrace.NewTracerProvider(sdktrace.WithSpanProcessor(sr))
	defer func() { _ = tp.Shutdown(context.Background()) }()
	prev := otel.GetTracerProvider()
	otel.SetTracerProvider(tp)
	defer otel.SetTracerProvider(prev)

	// 模拟鉴权拦截器：一律拒绝
	reject := func(context.Context, any, *grpc.UnaryServerInfo, grpc.UnaryHandler) (any, error) {
		return nil, status.Error(codes.Unauthenticated, "missing token")
	}

	lis := bufconn.Listen(1024 * 1024)
	gs := grpc.NewServer(
		grpc.StatsHandler(otelgrpc.NewServerHandler()),
		grpc.ChainUnaryInterceptor(reject),
	)
	gs.RegisterService(&testServiceDesc, struct{}{})
	go func() { _ = gs.Serve(lis) }()
	defer gs.Stop()

	conn, err := grpc.NewClient("passthrough:///bufnet",
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) {
			return lis.DialContext(ctx)
		}),
		grpc.WithTransportCredentials(insecure.NewCredentials()),
	)
	if err != nil {
		t.Fatalf("dial bufconn: %v", err)
	}
	defer conn.Close()

	err = conn.Invoke(context.Background(), testFullMethod, &emptypb.Empty{}, &emptypb.Empty{})
	if status.Code(err) != codes.Unauthenticated {
		t.Fatalf("期望 Unauthenticated, got %v (err=%v)", status.Code(err), err)
	}

	spans := sr.Ended()
	if len(spans) == 0 {
		t.Fatal("拦截器拒绝的调用应产生 span，实际没有")
	}
	found := false
	for _, s := range spans {
		if s.Name() == testSpanName {
			found = true
			// otelgrpc 将 gRPC 状态码映射到 span status
			t.Logf("span status code=%v desc=%q", s.Status().Code, s.Status().Description)
		}
	}
	if !found {
		names := make([]string, 0, len(spans))
		for _, s := range spans {
			names = append(names, s.Name())
		}
		t.Fatalf("未找到名为 %q 的 span, 实际 spans=%v", testSpanName, names)
	}
}

func TestOTelSpanForAllowedRPC(t *testing.T) {
	sr := tracetest.NewSpanRecorder()
	tp := sdktrace.NewTracerProvider(sdktrace.WithSpanProcessor(sr))
	defer func() { _ = tp.Shutdown(context.Background()) }()
	prev := otel.GetTracerProvider()
	otel.SetTracerProvider(tp)
	defer otel.SetTracerProvider(prev)

	lis := bufconn.Listen(1024 * 1024)
	gs := grpc.NewServer(grpc.StatsHandler(otelgrpc.NewServerHandler()))
	gs.RegisterService(&testServiceDesc, struct{}{})
	go func() { _ = gs.Serve(lis) }()
	defer gs.Stop()

	conn, err := grpc.NewClient("passthrough:///bufnet",
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) {
			return lis.DialContext(ctx)
		}),
		grpc.WithTransportCredentials(insecure.NewCredentials()),
	)
	if err != nil {
		t.Fatalf("dial bufconn: %v", err)
	}
	defer conn.Close()

	if err := conn.Invoke(context.Background(), testFullMethod, &emptypb.Empty{}, &emptypb.Empty{}); err != nil {
		t.Fatalf("正常调用失败: %v", err)
	}
	for _, s := range sr.Ended() {
		if s.Name() == testSpanName {
			return
		}
	}
	t.Fatalf("未找到名为 %q 的 span", testSpanName)
}
