package eventbus

// KAFKA_TOPIC_PREFIX 环境隔离测试：
//   - 纯单测：resolveTopic 解析规则、AllTopicsWithDLQ 保持逻辑名契约；
//   - 真 broker 冒烟（SMOKE_KAFKA_BROKERS 启用）：前缀同时作用于
//     EnsureTopics 预建 / Publish / Subscribe / 死信投递四处——
//     且用 metadata 直查 broker 钉死「物理名带前缀、裸逻辑名不存在」，
//     防止发/订阅双侧同错（都加错前缀也能自洽回路）的假绿。

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/segmentio/kafka-go"
)

func TestResolveTopicNoPrefix(t *testing.T) {
	t.Setenv("KAFKA_TOPIC_PREFIX", "")
	if got := resolveTopic("mistake.created"); got != "mistake.created" {
		t.Fatalf("空前缀应原样透传: got %s", got)
	}
}

func TestResolveTopicWithPrefix(t *testing.T) {
	t.Setenv("KAFKA_TOPIC_PREFIX", "dev.")
	if got := resolveTopic("mistake.created"); got != "dev.mistake.created" {
		t.Fatalf("应加前缀: got %s", got)
	}
	if got := resolveTopic("mistake.created.dlq"); got != "dev.mistake.created.dlq" {
		t.Fatalf("死信名同样加前缀: got %s", got)
	}
}

func TestResolveTopicPrefixTrimmed(t *testing.T) {
	t.Setenv("KAFKA_TOPIC_PREFIX", "  dev.  ")
	if got := resolveTopic("t"); got != "dev.t" {
		t.Fatalf("前缀应去空白: got %q", got)
	}
}

// AllTopicsWithDLQ 返回逻辑名（不含前缀）——前缀在 EnsureTopics 预建时解析，
// 若此处直接返回带前缀名会被 EnsureTopics 二次加前缀。
func TestAllTopicsWithDLQStayLogical(t *testing.T) {
	t.Setenv("KAFKA_TOPIC_PREFIX", "dev.")
	for _, topic := range AllTopicsWithDLQ() {
		if resolveTopic(topic) != "dev."+topic {
			t.Fatalf("逻辑名 %s 应仅被解析一次", topic)
		}
	}
	if got := AllTopicsWithDLQ()[0]; got != TopicMistakeCreated {
		t.Fatalf("应返回逻辑名: got %s", got)
	}
}

func TestKafkaTopicPrefixSmoke(t *testing.T) {
	brokers := smokeBrokers(t)
	const prefix = "smokepfx."
	t.Setenv("KAFKA_TOPIC_PREFIX", prefix)

	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()

	logical := "smoke.eventbus." + uuid.NewString()[:8]
	physical := prefix + logical

	// 1. EnsureTopics：传逻辑名，broker 上应建成带前缀物理名
	pub, con, err := NewKafka(brokers, "smoke-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	defer pub.Close()
	con.retryBase = 10 * time.Millisecond // 加速毒事件重试
	if err := EnsureTopics(ctx, brokers, logical, logical+".dlq"); err != nil {
		t.Fatalf("ensure topics: %v", err)
	}
	cli := &kafka.Client{Addr: kafka.TCP(brokers...), Timeout: 10 * time.Second}
	meta, err := cli.Metadata(ctx, &kafka.MetadataRequest{Topics: []string{physical, logical}})
	if err != nil {
		t.Fatalf("metadata: %v", err)
	}
	topicErr := map[string]error{}
	for _, mt := range meta.Topics {
		topicErr[mt.Name] = mt.Error
	}
	if err := topicErr[physical]; err != nil {
		t.Fatalf("物理 topic %s 应已预建: %v", physical, err)
	}
	if err := topicErr[logical]; !errors.Is(err, kafka.UnknownTopicOrPartition) {
		t.Fatalf("裸逻辑名 %s 不应存在（AllowAutoTopicCreation=false）: err=%v", logical, err)
	}

	// 2. Publish + Subscribe：双侧都按逻辑名调用，经前缀落在同一物理 topic。
	// handler 对正常事件成功、对毒事件恒失败（驱动第 3 步死信路径）。
	received := make(chan Event, 1)
	go func() {
		_ = con.Subscribe(ctx, logical, func(_ context.Context, e Event) error {
			if e.Type == "smoke.prefix-poison" {
				return errors.New("poison")
			}
			received <- e
			return nil
		})
	}()
	// 死信消费组先就位（订阅逻辑名 {topic}.dlq，物理应为 {prefix}{topic}.dlq）
	_, dlqCon, err := NewKafka(brokers, "smoke-dlq-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka dlq: %v", err)
	}
	dlqReceived := make(chan Event, 1)
	go func() {
		_ = dlqCon.Subscribe(ctx, logical+".dlq", func(_ context.Context, e Event) error {
			dlqReceived <- e
			return nil
		})
	}()
	time.Sleep(3 * time.Second) // 等两个 consumer group join

	want, err := NewEvent("smoke.prefix", map[string]string{"msg": "prefixed"})
	if err != nil {
		t.Fatal(err)
	}
	if err := pub.Publish(ctx, logical, "u", want); err != nil {
		t.Fatalf("publish: %v", err)
	}
	select {
	case got := <-received:
		if got.ID != want.ID {
			t.Fatalf("事件不一致: got %s want %s", got.ID, want.ID)
		}
	case <-ctx.Done():
		t.Fatal("带前缀 pub/sub 回路超时")
	}

	// 3. 死信：毒事件重试超限后应投递到 {prefix}{topic}.dlq
	poison, _ := NewEvent("smoke.prefix-poison", map[string]string{"n": "x"})
	if err := pub.Publish(ctx, logical, "u", poison); err != nil {
		t.Fatal(err)
	}
	select {
	case got := <-dlqReceived:
		if got.ID != poison.ID {
			t.Fatalf("死信事件 id 不符: got %s want %s", got.ID, poison.ID)
		}
	case <-ctx.Done():
		t.Fatal("带前缀死信主题未收到毒事件")
	}
}
