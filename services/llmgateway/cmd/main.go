package main

import (
	"context"
	"log"
	"os"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"
	"gopkg.in/yaml.v3"

	llmv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/metering"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/router"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/server"
)

// fileConfig 提供启动配置；配置 LLM_GATEWAY_CONFIG_DATA_ID 后，路由表由 Nacos 接管并热更新。
type fileConfig struct {
	Listen    string `yaml:"listen"`
	Providers map[string]struct {
		Type    string `yaml:"type"` // openai_compatible / mock
		BaseURL string `yaml:"base_url"`
		APIKey  string `yaml:"api_key"` // 支持 ${ENV_VAR} 展开
		// SupportsJSONSchema provider 级结构化输出开关，缺省 true；
		// false 时降级为 prompt 约定 + 响应提取校验（§9.2）
		SupportsJSONSchema *bool `yaml:"supports_json_schema"`
		// SupportsEmbedding provider 级 embedding 能力标记，缺省 true；
		// false 时该 provider 不参与 EMBED 路由（DeepSeek 无 embeddings API）
		SupportsEmbedding *bool `yaml:"supports_embeddings"`
		// OmitTemperature 用于 Kimi K3 等固定 temperature 的模型。
		OmitTemperature bool `yaml:"omit_temperature"`
		// Responses 仅 type: mock 有效：按模型 ID 覆盖罐头响应（缺省内置）
		Responses map[string]string `yaml:"responses"`
		Models    []struct {
			ID                       string `yaml:"id"`
			ContextWindow            int    `yaml:"context_window"`
			InputPriceMicroPer1K     int64  `yaml:"input_price_micro_per_1k"`
			OutputPriceMicroPer1K    int64  `yaml:"output_price_micro_per_1k"`
			SupportsStructuredOutput bool   `yaml:"supports_structured_output"`
		} `yaml:"models"`
	} `yaml:"providers"`
	Routes map[string]router.Route `yaml:"routes"`
}

func main() {
	cfgPath := os.Getenv("LLM_GATEWAY_CONFIG")
	if cfgPath == "" {
		cfgPath = "services/llmgateway/config.yaml"
	}
	raw, err := os.ReadFile(cfgPath)
	if err != nil {
		log.Fatalf("read config: %v", err)
	}
	expanded := os.ExpandEnv(string(raw))
	var cfg fileConfig
	if err := yaml.Unmarshal([]byte(expanded), &cfg); err != nil {
		log.Fatalf("parse config: %v", err)
	}

	providers := make(map[string]provider.Provider)
	for name, p := range cfg.Providers {
		if p.Type != "openai_compatible" && p.Type != "mock" {
			log.Fatalf("provider %s: unsupported type %q", name, p.Type)
		}
		models := make([]provider.ModelInfo, len(p.Models))
		for i, m := range p.Models {
			models[i] = provider.ModelInfo{
				ID:                       m.ID,
				ContextWindow:            m.ContextWindow,
				InputPriceMicroPer1K:     m.InputPriceMicroPer1K,
				OutputPriceMicroPer1K:    m.OutputPriceMicroPer1K,
				SupportsStructuredOutput: m.SupportsStructuredOutput,
			}
		}
		if p.Type == "mock" {
			// mock：无真实 API key 的联调/CI provider，models 省略时用内置 mock-* 清单
			providers[name] = provider.NewMock(name, models, p.Responses)
			continue
		}
		var opts []provider.Option
		if p.SupportsJSONSchema != nil {
			opts = append(opts, provider.WithJSONSchemaSupport(*p.SupportsJSONSchema))
		}
		if p.SupportsEmbedding != nil {
			opts = append(opts, provider.WithEmbeddingSupport(*p.SupportsEmbedding))
		}
		if p.OmitTemperature {
			opts = append(opts, provider.WithTemperatureOmitted(true))
		}
		providers[name] = provider.NewOpenAICompatible(name, p.BaseURL, p.APIKey, models, opts...)
	}

	rt := router.New(providers, router.Config{Routes: cfg.Routes})
	stopRouteWatch, err := startNacosRouteWatch(rt)
	if err != nil {
		log.Fatalf("Nacos route config: %v", err)
	}
	defer stopRouteWatch()

	// DATABASE_URL 未配置时计量降级为仅日志（配额/统计接口同样降级），不阻断启动
	var pool *pgxpool.Pool
	if dsn := os.Getenv("DATABASE_URL"); dsn != "" {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		pool, err = pgxpool.New(ctx, dsn)
		cancel()
		if err != nil {
			log.Fatalf("connect postgres: %v", err)
		}
		defer pool.Close()
	} else {
		log.Printf("DATABASE_URL not set: metering degraded to log-only, quota/stats disabled")
	}

	meter := metering.New(pool)

	// 鉴权 fail-closed：llm-gateway 仅接受 internal 服务间令牌（成本敏感服务，
	// 终端用户 access token 不可直连）；dev 模式回退 x-user-id 与其他服务对齐
	devMode := auth.DevModeFromEnv()
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", devMode)
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}

	// LLM_DAILY_QUOTA：每用户每日成功调用上限，0/未配置 = 不限
	var dailyQuota int64
	if v := os.Getenv("LLM_DAILY_QUOTA"); v != "" {
		dailyQuota, err = strconv.ParseInt(v, 10, 64)
		if err != nil {
			log.Fatalf("parse LLM_DAILY_QUOTA: %v", err)
		}
	}

	// grpcx 统一装配：OTel stats handler + Nacos 注册 + 信号驱动优雅退出
	grpcx.ServeWithOptions(cfg.Listen, func(gs *grpc.Server) {
		llmv1.RegisterLLMGatewayServiceServer(gs, server.NewLLMGatewayServer(rt, pool, meter, dailyQuota))
	}, []grpc.UnaryServerInterceptor{auth.UnaryInternalInterceptor(authMgr, devMode, "llmgateway")},
		grpcx.WithServiceName("llmgateway"), grpcx.WithNacos())
	// 进程退出前 flush 计量缓冲
	meter.Close()
}
