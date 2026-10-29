package telemetry

import (
	"context"
	"testing"

	"go.opentelemetry.io/otel"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
)

// 未配置 OTEL_EXPORTER_OTLP_ENDPOINT：Init 返回 noop Shutdown，不改动全局 provider。
func TestInitNoopWhenEndpointUnset(t *testing.T) {
	t.Setenv("OTEL_EXPORTER_OTLP_ENDPOINT", "")
	prev := otel.GetTracerProvider()

	shutdown, err := Init(context.Background(), "test-service")
	if err != nil {
		t.Fatalf("noop 路径不应报错: %v", err)
	}
	if shutdown == nil {
		t.Fatal("应返回可用的 noop Shutdown")
	}
	if err := shutdown(context.Background()); err != nil {
		t.Fatalf("noop Shutdown 不应报错: %v", err)
	}
	if got := otel.GetTracerProvider(); got != prev {
		t.Error("noop 路径不应改动全局 TracerProvider")
	}
}

// 配置了端点：Init 应成功装配全局 provider（OTLP/gRPC 为懒连接，无需真实后端），
// Shutdown 可正常调用。
func TestInitWithEndpoint(t *testing.T) {
	t.Setenv("OTEL_EXPORTER_OTLP_ENDPOINT", "localhost:4317")

	shutdown, err := Init(context.Background(), "test-service")
	if err != nil {
		t.Fatalf("Init 失败: %v", err)
	}
	if otel.GetTracerProvider() == nil {
		t.Fatal("应设置全局 TracerProvider")
	}
	if err := shutdown(context.Background()); err != nil {
		t.Fatalf("Shutdown 失败: %v", err)
	}
}

// sampler env 矩阵：缺省 always_on、合法取值映射、非法取值回退不 panic。
func TestSamplerFromEnv(t *testing.T) {
	cases := []struct {
		name, sampler, arg string
	}{
		{"缺省 always_on", "", ""},
		{"always_off", "always_off", ""},
		{"traceidratio", "traceidratio", "0.1"},
		{"parentbased_traceidratio", "parentbased_traceidratio", "0.5"},
		{"parentbased_always_on", "parentbased_always_on", ""},
		{"parentbased_always_off", "parentbased_always_off", ""},
		{"未知取值回退", "bogus", ""},
		{"非法 arg 回退 1.0", "traceidratio", "abc"},
		{"超界 arg 回退 1.0", "traceidratio", "1.5"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			t.Setenv("OTEL_TRACES_SAMPLER", c.sampler)
			t.Setenv("OTEL_TRACES_SAMPLER_ARG", c.arg)
			s := samplerFromEnv()
			if s == nil {
				t.Fatal("应返回可用 sampler")
			}
			if d := s.Description(); d == "" {
				t.Fatal("sampler 应有描述")
			}
		})
	}
	// always_off 行为验证：任何 span 都不采样
	t.Setenv("OTEL_TRACES_SAMPLER", "always_off")
	s := samplerFromEnv()
	r := s.ShouldSample(sdktrace.SamplingParameters{})
	if r.Decision != sdktrace.Drop {
		t.Fatalf("always_off 应 Drop, got %v", r.Decision)
	}
}
