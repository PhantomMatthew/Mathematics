package eventbus

// handleWithRetry 单元测试（无需真实 Kafka）：重试次数、死信投递、死信不可用时
// 返回错误（Subscribe 退出、offset 不提交、事件不丢）。

import (
	"context"
	"encoding/json"
	"errors"
	"testing"

	"github.com/google/uuid"
	"github.com/segmentio/kafka-go"
)

type fakeDLQPublisher struct {
	topics []string
	events []Event
	err    error
}

func (f *fakeDLQPublisher) Publish(_ context.Context, topic, _ string, e Event) error {
	f.topics = append(f.topics, topic)
	f.events = append(f.events, e)
	return f.err
}

func testConsumer(dlq Publisher) *KafkaConsumer {
	return &KafkaConsumer{dlq: dlq, retryBase: 1} // 1ns 退避，测试加速
}

func TestHandleWithRetry_EventualSuccess(t *testing.T) {
	calls := 0
	c := testConsumer(&fakeDLQPublisher{})
	err := c.handleWithRetry(context.Background(), "t", Event{ID: uuid.NewString()},
		func(context.Context, Event) error {
			calls++
			if calls < 3 {
				return errors.New("boom")
			}
			return nil
		})
	if err != nil {
		t.Fatalf("第 3 次成功应返回 nil, got %v", err)
	}
	if calls != 3 {
		t.Fatalf("handler 调用 %d 次, want 3", calls)
	}
}

func TestHandleWithRetry_DLQ(t *testing.T) {
	dlq := &fakeDLQPublisher{}
	c := testConsumer(dlq)
	e := Event{ID: uuid.NewString(), Type: "t"}
	calls := 0
	err := c.handleWithRetry(context.Background(), "t", e, func(context.Context, Event) error {
		calls++
		return errors.New("always fails")
	})
	if err != nil {
		t.Fatalf("死信投递成功应视为已处理（提交 offset），got %v", err)
	}
	if calls != handleMaxAttempts {
		t.Fatalf("handler 调用 %d 次, want %d", calls, handleMaxAttempts)
	}
	if len(dlq.topics) != 1 || dlq.topics[0] != "t.dlq" {
		t.Fatalf("死信应投递 t.dlq, got %v", dlq.topics)
	}
	if len(dlq.events) != 1 || dlq.events[0].ID != e.ID {
		t.Fatal("死信事件应为原事件")
	}
}

func TestHandleWithRetry_NoDLQ_ReturnsError(t *testing.T) {
	c := testConsumer(nil)
	err := c.handleWithRetry(context.Background(), "t", Event{ID: uuid.NewString()},
		func(context.Context, Event) error { return errors.New("always fails") })
	if err == nil {
		t.Fatal("无死信且重试超限应返回错误（Subscribe 退出，offset 不提交）")
	}
}

func TestHandleWithRetry_DLQFailure_ReturnsError(t *testing.T) {
	c := testConsumer(&fakeDLQPublisher{err: errors.New("dlq down")})
	err := c.handleWithRetry(context.Background(), "t", Event{ID: uuid.NewString()},
		func(context.Context, Event) error { return errors.New("always fails") })
	if err == nil {
		t.Fatal("死信投递失败应返回错误（事件不丢，等待重启重投）")
	}
}

// 无法解析事件封存：ID 含位点信息，payload 以 JSON 字符串承载原文，
// 保证死信投递的二次序列化必然成功（RawMessage 直接放原文会再次失败）。
func TestUnparseableEvent(t *testing.T) {
	m := kafka.Message{Topic: "t", Partition: 2, Offset: 42, Value: []byte("garbage{{{")}
	e := unparseableEvent("t", m)
	if e.ID != "unparseable-t-2-42" {
		t.Fatalf("ID = %q", e.ID)
	}
	var raw string
	if err := json.Unmarshal(e.Payload, &raw); err != nil || raw != "garbage{{{" {
		t.Fatalf("payload 应封存原文: raw=%q err=%v", raw, err)
	}
	if _, err := json.Marshal(e); err != nil {
		t.Fatalf("死信事件必须可序列化: %v", err)
	}
	if e.OccurredAt.IsZero() {
		t.Fatal("消息无 Time 时应回填当前时间")
	}
}

// Close 级联关闭 DLQ writer：关闭后 Publish 失败；kafka.Writer.Close 幂等，
// publisher/consumer 双侧重复关闭安全。
func TestConsumerCloseCascadesDLQWriter(t *testing.T) {
	pub, con, err := NewKafka([]string{"localhost:9092"}, "g-close")
	if err != nil {
		t.Fatal(err)
	}
	if err := con.Close(); err != nil {
		t.Fatalf("consumer Close: %v", err)
	}
	e := Event{ID: uuid.NewString()}
	if err := pub.Publish(context.Background(), "t", "k", e); err == nil {
		t.Fatal("writer 已关闭，Publish 应失败")
	}
	if err := con.Close(); err != nil {
		t.Fatalf("重复 Close 应安全: %v", err)
	}
	if err := pub.Close(); err != nil {
		t.Fatalf("共享 writer 重复 Close 应安全: %v", err)
	}
}
