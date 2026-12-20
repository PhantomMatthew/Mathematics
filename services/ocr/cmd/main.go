package main

import (
	"context"
	"log"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/ocr/internal/clients"
	"github.com/phantommatthew/mathematics/services/ocr/internal/consumer"
	"github.com/phantommatthew/mathematics/services/ocr/internal/provider"
	"github.com/phantommatthew/mathematics/services/ocr/internal/worker"
)

// ocr-svc：OCR 任务调度 + 供应商调用 + AI 知识点推荐（ARCHITECTURE.md §5.1，纯 worker 无对外 RPC）。
// 事件链路：消费 mistake.created 生成 ocr_tasks（internal/consumer）；识别完成后经 outbox 发
// mistake.recognized（internal/worker），ApplyOcrResult gRPC 保留为补偿通道。

func main() {
	dsn := envOr("DATABASE_URL", "postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable")
	mistakeAddr := envOr("MISTAKE_SVC_ADDR_INTERNAL", "localhost:9101")
	llmAddr := envOr("LLM_GATEWAY_ADDR", "localhost:9100")

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		log.Fatalf("connect postgres: %v", err)
	}
	defer pool.Close()

	// 服务间回写用内部令牌；fail-closed 校验同上（dev 模式密钥为空时回退 x-user-id，见 pkg/auth）
	authMgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", auth.DevModeFromEnv())
	if err != nil {
		log.Fatalf("auth config: %v", err)
	}
	writer, err := clients.NewOcrResultWriter(mistakeAddr, authMgr)
	if err != nil {
		log.Fatalf("mistake client: %v", err)
	}

	// OCR_PROVIDER 选择供应商：mathpix（需 MATHPIX_APP_ID/APP_KEY，image_url 实为 object_key，
	// 经 pkg/storage 预签名 GET URL 传给 Mathpix，故还需 OBJECT_STORAGE=s3 + S3_*，启动期校验，
	// 见 provider/mathpix.go）；paddleocr（自托管 PaddleOCR sidecar，PADDLEOCR_ENDPOINT 默认
	// http://localhost:8900/ocr）；kimi/kimi-coding/glm（OpenAI 兼容视觉模型，图片转 Base64 上传）。
	// 后三者的 object_key 取图均需 OBJECT_STORAGE=s3 + S3_*；默认 mock
	var p provider.OcrProvider
	switch os.Getenv("OCR_PROVIDER") {
	case "mathpix":
		// 真实供应商包熔断器：连续故障时快速失败（ErrCircuitOpen 延迟回队但不计重试，见 worker）
		mp := provider.NewMathpixProvider()
		// fail-fast：拿不到存储句柄时所有 object_key 任务都会不可重试失败，启动即暴露
		if err := mp.StorageReady(); err != nil {
			log.Fatalf("mathpix storage: %v", err)
		}
		p = provider.NewBreaker(mp)
	case "paddleocr":
		p = provider.NewBreaker(provider.NewPaddleOCRProvider())
	case "kimi":
		p = provider.NewBreaker(provider.NewKimiVisionProvider())
	case "kimi-coding", "kimi_coding":
		p = provider.NewBreaker(provider.NewKimiCodingVisionProvider())
	case "glm":
		p = provider.NewBreaker(provider.NewGLMVisionProvider())
	default:
		p = provider.NewMockProvider()
	}
	log.Printf("ocr provider: %s", p.Name())

	// 知识点打标：llm-gateway TAG_KP（internal 令牌鉴权；识别成功后回写前调用，失败降级空列表）
	tagger, err := clients.NewLLMClient(llmAddr, mistakeAddr,
		envOr("KNOWLEDGE_SVC_ADDR_INTERNAL", "localhost:9104"), authMgr)
	if err != nil {
		log.Fatalf("llm-gateway client: %v", err)
	}

	w := worker.New(pool, p, writer, tagger)
	runCtx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	// KAFKA_BROKERS 配置时启动事件消费：mistake.created → 生成 OCR 任务（§5.2）。
	// 未配置时跳过（NewConsumerFromEnv 的 Noop 不启动），纯靠 RPC 补偿链路也能跑通。
	if os.Getenv("KAFKA_BROKERS") != "" {
		ec := eventbus.NewConsumerFromEnv(consumer.Name)
		defer ec.Close()
		h := consumer.New(pool)
		go func() {
			if err := ec.Subscribe(runCtx, eventbus.TopicMistakeCreated, h.HandleMistakeCreated); err != nil && runCtx.Err() == nil {
				log.Printf("consume %s: %v", eventbus.TopicMistakeCreated, err)
			}
		}()
		log.Printf("kafka consumer started (group=%s topic=%s)", consumer.Name, eventbus.TopicMistakeCreated)
	}

	log.Printf("ocr worker started (interval 2s, mistake-svc=%s)", mistakeAddr)
	w.Run(runCtx)
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
