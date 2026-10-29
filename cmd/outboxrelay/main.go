package main

import (
	"context"
	"log"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
)

// outbox-relay：轮询各服务 outbox_events 表，投递 Kafka（ARCHITECTURE.md §5.3）。
// KAFKA_BROKERS 未配置时退出（事件滞留表内，Kafka 恢复后重启 relay 补投）。

func main() {
	dsn := envOr("DATABASE_URL", "postgres://postgres:postgres@localhost:5432/mistakes?sslmode=disable")
	brokers := strings.Split(os.Getenv("KAFKA_BROKERS"), ",")
	if len(brokers) == 0 || brokers[0] == "" {
		log.Fatal("KAFKA_BROKERS 未配置，relay 退出（事件安全滞留 outbox 表）")
	}

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		log.Fatalf("connect postgres: %v", err)
	}
	defer pool.Close()

	pub, _, err := eventbus.NewKafka(brokers, "outbox-relay")
	if err != nil {
		log.Fatalf("kafka 传输配置（KAFKA_SASL_*/KAFKA_TLS*）: %v", err)
	}
	defer pub.Close()

	// 预建业务主题与死信主题，消除 auto-create 与首个 produce 的竞态（失败不致命，auto-create 兜底）
	ensureCtx, ensureCancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer ensureCancel()
	if err := eventbus.EnsureTopics(ensureCtx, brokers, eventbus.AllTopicsWithDLQ()...); err != nil {
		log.Printf("预建主题失败（依赖 broker auto-create 兜底）: %v", err)
	}

	runCtx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	log.Printf("outbox-relay started, brokers=%v", brokers)
	outbox.NewRelay(pool, pub).Run(runCtx)
}

func envOr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}
