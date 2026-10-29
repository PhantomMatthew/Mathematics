package grpcx_test

import (
	"context"
	"strings"
	"testing"

	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/phantommatthew/mathematics/pkg/grpcx"
)

func TestUnaryRecoveryInterceptor(t *testing.T) {
	interceptor := grpcx.UnaryRecoveryInterceptor()
	info := &grpc.UnaryServerInfo{FullMethod: "/test.v1.TestService/Panic"}
	ctx := context.Background()

	// handler panic：应恢复并返回 Internal，且 message 不泄露 panic 详情
	panicHandler := func(context.Context, any) (any, error) {
		panic("boom-secret-detail")
	}
	resp, err := interceptor(ctx, nil, info, panicHandler)
	if resp != nil {
		t.Errorf("panic 后响应应为 nil, got %v", resp)
	}
	if status.Code(err) != codes.Internal {
		t.Fatalf("panic 后应返回 Internal, got %v (err=%v)", status.Code(err), err)
	}
	if strings.Contains(err.Error(), "boom-secret-detail") {
		t.Errorf("错误信息泄露 panic 详情: %v", err)
	}

	// 服务继续可用：第二次正常调用成功
	okHandler := func(context.Context, any) (any, error) { return "ok", nil }
	resp, err = interceptor(ctx, nil, info, okHandler)
	if err != nil {
		t.Fatalf("正常调用不应出错: %v", err)
	}
	if resp != "ok" {
		t.Fatalf("正常调用响应错误: %v", resp)
	}
}

func TestStreamRecoveryInterceptor(t *testing.T) {
	interceptor := grpcx.StreamRecoveryInterceptor()
	info := &grpc.StreamServerInfo{FullMethod: "/test.v1.TestService/Stream"}

	panicHandler := func(any, grpc.ServerStream) error {
		panic("boom-secret-detail")
	}
	err := interceptor(nil, nil, info, panicHandler)
	if status.Code(err) != codes.Internal {
		t.Fatalf("panic 后应返回 Internal, got %v (err=%v)", status.Code(err), err)
	}
	if strings.Contains(err.Error(), "boom-secret-detail") {
		t.Errorf("错误信息泄露 panic 详情: %v", err)
	}

	okHandler := func(any, grpc.ServerStream) error { return nil }
	if err := interceptor(nil, nil, info, okHandler); err != nil {
		t.Fatalf("正常调用不应出错: %v", err)
	}
}
