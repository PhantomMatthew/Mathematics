package eventbus

// Kafka 冒烟测试：真实集群 pub/sub 回路（SMOKE_KAFKA_BROKERS 启用，默认跳过）。
// 起法：make compose-up（deploy/compose 的 kafka 服务，KRaft 单机）。

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/segmentio/kafka-go"
)

func smokeBrokers(t *testing.T) []string {
	t.Helper()
	v := os.Getenv("SMOKE_KAFKA_BROKERS")
	if v == "" {
		t.Skip("SMOKE_KAFKA_BROKERS not set")
	}
	return strings.Split(v, ",")
}

func TestKafkaPubSubSmoke(t *testing.T) {
	brokers := smokeBrokers(t)
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	topic := "smoke.eventbus." + uuid.NewString()[:8]
	pub, con, err := NewKafka(brokers, "smoke-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	defer pub.Close()
	if err := EnsureTopics(ctx, brokers, topic); err != nil {
		t.Fatalf("ensure topic: %v", err)
	}

	// 先起消费（Subscribe 从 FirstOffset 开始，先就位避免 join 窗口竞态）
	received := make(chan Event, 1)
	go func() {
		_ = con.Subscribe(ctx, topic, func(_ context.Context, e Event) error {
			received <- e
			return nil
		})
	}()
	time.Sleep(3 * time.Second) // 等 consumer group join

	want, err := NewEvent("smoke.ping", map[string]string{"msg": "hello-kafka"})
	if err != nil {
		t.Fatal(err)
	}
	if err := pub.Publish(ctx, topic, "user-1", want); err != nil {
		t.Fatalf("publish: %v", err)
	}

	select {
	case got := <-received:
		if got.ID != want.ID || got.Type != "smoke.ping" {
			t.Fatalf("事件不一致: got %+v want id=%s", got, want.ID)
		}
	case <-ctx.Done():
		t.Fatal("30s 内未消费到事件")
	}
}

// 失败重投冒烟：msg1 首次处理失败后原地重试成功，且后续 msg2 正常消费
// （钉死「失败不丢、不阻塞后续消息」——offset 累积提交语义下旧实现会丢 msg1）。
func TestKafkaRedeliverSmoke(t *testing.T) {
	brokers := smokeBrokers(t)
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()

	topic := "smoke.eventbus." + uuid.NewString()[:8]
	pub, con, err := NewKafka(brokers, "smoke-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	defer pub.Close()
	if err := EnsureTopics(ctx, brokers, topic); err != nil {
		t.Fatalf("ensure topic: %v", err)
	}

	type result struct {
		id      string
		attempt int
	}
	received := make(chan result, 8)
	failOnce := make(map[string]bool)
	go func() {
		_ = con.Subscribe(ctx, topic, func(_ context.Context, e Event) error {
			attempt := 1
			if !failOnce[e.ID] {
				failOnce[e.ID] = true
				return errors.New("首次处理失败")
			}
			_ = attempt
			received <- result{id: e.ID}
			return nil
		})
	}()
	time.Sleep(3 * time.Second)

	e1, _ := NewEvent("smoke.retry", map[string]string{"n": "1"})
	e2, _ := NewEvent("smoke.retry", map[string]string{"n": "2"})
	if err := pub.Publish(ctx, topic, "u", e1); err != nil {
		t.Fatal(err)
	}
	if err := pub.Publish(ctx, topic, "u", e2); err != nil {
		t.Fatal(err)
	}

	got := map[string]bool{}
	for len(got) < 2 {
		select {
		case r := <-received:
			got[r.id] = true
		case <-ctx.Done():
			t.Fatalf("超时：只消费到 %v（e1 重投/e2 到达均须成功）", got)
		}
	}
	if !got[e1.ID] || !got[e2.ID] {
		t.Fatalf("两事件都应消费成功, got %v", got)
	}
}

// 死信冒烟：handler 恒失败 → 重试超限后事件投递到 {topic}.dlq。
func TestKafkaDLQSmoke(t *testing.T) {
	brokers := smokeBrokers(t)
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()

	topic := "smoke.eventbus." + uuid.NewString()[:8]
	pub, con, err := NewKafka(brokers, "smoke-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	defer pub.Close()
	con.retryBase = 10 * time.Millisecond // 加速重试
	if err := EnsureTopics(ctx, brokers, topic, topic+".dlq"); err != nil {
		t.Fatalf("ensure topic: %v", err)
	}

	go func() {
		_ = con.Subscribe(ctx, topic, func(context.Context, Event) error {
			return errors.New("poison")
		})
	}()
	time.Sleep(3 * time.Second)

	bad, _ := NewEvent("smoke.poison", map[string]string{"n": "x"})
	if err := pub.Publish(ctx, topic, "u", bad); err != nil {
		t.Fatal(err)
	}

	// 消费死信主题验证到达（独立消费组，FirstOffset）
	_, dlqCon, err := NewKafka(brokers, "smoke-dlq-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka dlq: %v", err)
	}
	dlqReceived := make(chan Event, 1)
	go func() {
		_ = dlqCon.Subscribe(ctx, topic+".dlq", func(_ context.Context, e Event) error {
			dlqReceived <- e
			return nil
		})
	}()

	select {
	case got := <-dlqReceived:
		if got.ID != bad.ID {
			t.Fatalf("死信事件 id 不符: got %s want %s", got.ID, bad.ID)
		}
	case <-ctx.Done():
		t.Fatal("60s 内死信主题未收到事件")
	}
}

// 无法解析事件冒烟：原始字节非法 JSON → 与处理失败同走向，投递到 {topic}.dlq，
// 原文封存在 payload（JSON 字符串），且 offset 提交、不阻塞后续消息。
func TestKafkaUnparseableToDLQSmoke(t *testing.T) {
	brokers := smokeBrokers(t)
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()

	topic := "smoke.eventbus." + uuid.NewString()[:8]
	pub, con, err := NewKafka(brokers, "smoke-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	defer pub.Close()
	if err := EnsureTopics(ctx, brokers, topic, topic+".dlq"); err != nil {
		t.Fatalf("ensure topic: %v", err)
	}

	handled := make(chan Event, 1)
	go func() {
		_ = con.Subscribe(ctx, topic, func(_ context.Context, e Event) error {
			handled <- e
			return nil
		})
	}()
	time.Sleep(3 * time.Second) // 等 consumer group join

	// 直接写非法 JSON 原始字节（绕过 Publish 的 marshal）
	garbage := []byte("this-is-not-json{{{")
	if err := pub.w.WriteMessages(ctx, kafka.Message{Topic: topic, Key: []byte("u"), Value: garbage}); err != nil {
		t.Fatalf("write garbage: %v", err)
	}
	// 紧随其后一条正常事件：验证毒消息不阻塞分区
	good, _ := NewEvent("smoke.after-poison", map[string]string{"n": "ok"})
	if err := pub.Publish(ctx, topic, "u", good); err != nil {
		t.Fatal(err)
	}

	// 毒消息应出现在死信主题，payload 封存原文
	_, dlqCon, err := NewKafka(brokers, "smoke-dlq-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka dlq: %v", err)
	}
	dlqReceived := make(chan Event, 1)
	go func() {
		_ = dlqCon.Subscribe(ctx, topic+".dlq", func(_ context.Context, e Event) error {
			dlqReceived <- e
			return nil
		})
	}()

	select {
	case got := <-dlqReceived:
		if !strings.HasPrefix(got.ID, "unparseable-"+topic+"-") {
			t.Fatalf("死信事件 id 应含位点信息: got %s", got.ID)
		}
		var raw string
		if err := json.Unmarshal(got.Payload, &raw); err != nil || raw != string(garbage) {
			t.Fatalf("死信 payload 应封存原文: got %s err %v", got.Payload, err)
		}
	case <-ctx.Done():
		t.Fatal("60s 内死信主题未收到无法解析事件")
	}

	// 后续正常事件应照常消费（毒消息已提交 offset，不阻塞）
	select {
	case got := <-handled:
		if got.ID != good.ID {
			t.Fatalf("后续事件 id 不符: got %s want %s", got.ID, good.ID)
		}
	case <-ctx.Done():
		t.Fatal("毒消息阻塞了后续正常事件")
	}
}
