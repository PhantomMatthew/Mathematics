package outbox

// relay → 真实 Kafka 端到端冒烟（SMOKE_DATABASE_URL + SMOKE_KAFKA_BROKERS 同时启用，默认跳过）：
// outbox 表落事件 → flushOnce 经 KafkaPublisher 投递 → 从 Kafka 最早位点读回校验 topic/key/payload。

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/segmentio/kafka-go"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
)

func TestRelayFlushToKafkaSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	brokersEnv := os.Getenv("SMOKE_KAFKA_BROKERS")
	if dsn == "" || brokersEnv == "" {
		t.Skip("SMOKE_DATABASE_URL / SMOKE_KAFKA_BROKERS not set")
	}
	brokers := strings.Split(brokersEnv, ",")
	// 超时要宽：全量并行跑时共享 PG/Kafka 上有其他包滞留事件待排空 + 新建主题 leader 选举
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()

	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	// 业务侧：同事务落 outbox（topic 用独立测试主题）。
	// 预建全部业务主题 + 测试主题：① 消除 auto-create 与首个 produce 的 leader 选举竞态；
	// ② 共享库里其他测试滞留的业务事件能被本测试的 flush 循环一并排空。
	topic := "smoke.relay." + uuid.NewString()[:8]
	if err := eventbus.EnsureTopics(ctx, brokers, append(eventbus.AllTopics(), topic)...); err != nil {
		t.Fatalf("ensure topic: %v", err)
	}
	// 清理本测试历史运行的滞留事件（smoke.relay.* 命名空间仅本测试使用）
	if _, err := pool.Exec(ctx, `DELETE FROM outbox_events WHERE event_type LIKE 'smoke.relay.%'`); err != nil {
		t.Fatal(err)
	}
	e, err := eventbus.NewEvent("smoke.relayed", map[string]string{"mistake_id": "relay-kafka-1"})
	if err != nil {
		t.Fatal(err)
	}
	if err := (Publisher{}).Publish(ctx, pool, topic, "user-smoke", e); err != nil {
		t.Fatalf("outbox publish: %v", err)
	}

	// relay 投递到真实 Kafka。共享库可能有其他测试的滞留事件（主题未必建过），
	// 且新建主题存在 leader 选举竞态——循环 flush 直到本事件投递（生产 relay 即循环语义）。
	pub, _, err := eventbus.NewKafka(brokers, "outbox-relay-smoke")
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	defer pub.Close()
	relay := NewRelay(pool, pub)
	deadline := time.Now().Add(60 * time.Second)
	for {
		if _, err := relay.flushOnce(ctx); err != nil {
			t.Logf("flush（将重试）: %v", err)
		}
		var published bool
		if err := pool.QueryRow(ctx,
			`SELECT published_at IS NOT NULL FROM outbox_events WHERE event_id = $1`, e.ID,
		).Scan(&published); err != nil {
			t.Fatal(err)
		}
		if published {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("60s 内事件未投递")
		}
		time.Sleep(500 * time.Millisecond)
	}

	// 从 Kafka 最早位点读回（独立 reader，绕开 Consumer 的 LastOffset 语义）
	r := kafka.NewReader(kafka.ReaderConfig{
		Brokers:     brokers,
		Topic:       topic,
		GroupID:     "smoke-verify-" + uuid.NewString()[:8],
		StartOffset: kafka.FirstOffset,
		MaxWait:     3 * time.Second,
	})
	defer r.Close()
	msg, err := r.ReadMessage(ctx)
	if err != nil {
		t.Fatalf("read back: %v", err)
	}
	if string(msg.Key) != "user-smoke" {
		t.Fatalf("key 错误: %q（Hash 分区依赖 key=user_id 保序）", msg.Key)
	}
	var got eventbus.Event
	if err := json.Unmarshal(msg.Value, &got); err != nil {
		t.Fatalf("payload 解码: %v", err)
	}
	if got.ID != e.ID || got.Type != topic { // relay 以 topic 为事件 Type（与生产约定一致）
		t.Fatalf("事件不一致: got %+v want id=%s type=%s", got, e.ID, topic)
	}

	// outbox 行已标记 published_at（relay 不重复投递的凭据）
	var published bool
	if err := pool.QueryRow(ctx,
		`SELECT published_at IS NOT NULL FROM outbox_events WHERE event_id = $1`, e.ID,
	).Scan(&published); err != nil {
		t.Fatal(err)
	}
	if !published {
		t.Fatal("published_at 未标记")
	}
	if _, err := pool.Exec(ctx, `DELETE FROM outbox_events WHERE event_id = $1`, e.ID); err != nil {
		t.Fatal(err)
	}
}
