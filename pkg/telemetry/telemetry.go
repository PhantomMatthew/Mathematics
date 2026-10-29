// Package telemetry 提供各服务统一的 OpenTelemetry 初始化。
//
// 配置了 OTEL_EXPORTER_OTLP_ENDPOINT 环境变量时走 OTLP gRPC exporter；
// 未配置时不做任何初始化（保持全局 noop TracerProvider），服务照常启动、零成本。
//
// 采样：OTEL_TRACES_SAMPLER / OTEL_TRACES_SAMPLER_ARG（OTel 标准取值）：
// always_on（缺省）| always_off | traceidratio | parentbased_always_on |
// parentbased_always_off | parentbased_traceidratio；ARG 为 traceidratio 类的
// 采样率（0~1，缺省 1.0）。缺省 always_on 仅为本地便利——生产务必显式配置
// parentbased_traceidratio（如 0.1）控制链路量级，全量采样会打爆后端。
package telemetry

import (
	"context"
	"log"
	"os"
	"strconv"
	"strings"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/propagation"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"

	"go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracegrpc"
)

// Shutdown 进程退出前调用，冲刷并关闭 exporter；noop 场景下为空操作。
type Shutdown func(context.Context) error

// Init 初始化全局 TracerProvider，serviceName 写入 resource 的 service.name。
// endpoint 固定走 OTLP/gRPC，端口、TLS、header 等均沿用官方 OTEL_EXPORTER_OTLP_* 环境变量约定。
func Init(ctx context.Context, serviceName string) (Shutdown, error) {
	if os.Getenv("OTEL_EXPORTER_OTLP_ENDPOINT") == "" {
		// 未配置导出端点：不设置全局 provider，otelgrpc 自动退化为 noop。
		return func(context.Context) error { return nil }, nil
	}

	res, err := resource.New(ctx,
		resource.WithAttributes(attribute.String("service.name", serviceName)),
		resource.WithFromEnv(), // OTEL_RESOURCE_ATTRIBUTES / OTEL_SERVICE_NAME 可覆盖
	)
	if err != nil {
		return nil, err
	}

	exp, err := otlptracegrpc.New(ctx)
	if err != nil {
		return nil, err
	}

	tp := sdktrace.NewTracerProvider(
		sdktrace.WithResource(res),
		sdktrace.WithBatcher(exp),
		sdktrace.WithSampler(samplerFromEnv()),
	)
	otel.SetTracerProvider(tp)
	otel.SetTextMapPropagator(propagation.NewCompositeTextMapPropagator(
		propagation.TraceContext{}, propagation.Baggage{}))
	return tp.Shutdown, nil
}

// samplerFromEnv 按 OTEL_TRACES_SAMPLER/OTEL_TRACES_SAMPLER_ARG 构造采样器；
// 未配置或取值未知时回退 AlwaysSample（缺省保持现状），未知取值打日志告警。
func samplerFromEnv() sdktrace.Sampler {
	arg := 1.0
	if raw := strings.TrimSpace(os.Getenv("OTEL_TRACES_SAMPLER_ARG")); raw != "" {
		v, err := strconv.ParseFloat(raw, 64)
		if err != nil || v < 0 || v > 1 {
			log.Printf("telemetry: OTEL_TRACES_SAMPLER_ARG=%q 非法（须为 0~1），按 1.0 处理", raw)
		} else {
			arg = v
		}
	}
	switch strings.ToLower(strings.TrimSpace(os.Getenv("OTEL_TRACES_SAMPLER"))) {
	case "", "always_on":
		return sdktrace.AlwaysSample()
	case "always_off":
		return sdktrace.NeverSample()
	case "traceidratio":
		return sdktrace.TraceIDRatioBased(arg)
	case "parentbased_always_on":
		return sdktrace.ParentBased(sdktrace.AlwaysSample())
	case "parentbased_always_off":
		return sdktrace.ParentBased(sdktrace.NeverSample())
	case "parentbased_traceidratio":
		return sdktrace.ParentBased(sdktrace.TraceIDRatioBased(arg))
	default:
		log.Printf("telemetry: 未知 OTEL_TRACES_SAMPLER=%q，回退 always_on", os.Getenv("OTEL_TRACES_SAMPLER"))
		return sdktrace.AlwaysSample()
	}
}
