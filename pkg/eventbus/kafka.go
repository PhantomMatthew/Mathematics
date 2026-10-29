package eventbus

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"math/rand/v2"
	"time"

	"github.com/segmentio/kafka-go"
)

// KafkaPublisher 直接写 Kafka（给 outbox relay 用；业务服务请走 outbox）。
type KafkaPublisher struct {
	w *kafka.Writer
}

// KafkaConsumer 消费指定 topic（consumer group 按服务名）。
// dlq 非 nil 时，handler 连续失败超限或事件无法解析的消息投递到 {topic}.dlq 死信主题。
// retryBase 为原地重试退避基数（测试可调小加速）。
type KafkaConsumer struct {
	brokers   []string
	group     string
	dlq       Publisher
	retryBase time.Duration
	dialer    *kafka.Dialer // nil = 默认 plaintext（见 kafka_transport.go）
}

// NewKafka 构造 Kafka 实现。group 为消费组名（每服务一个，如 "review-svc"）。
// 返回的 consumer 自带死信投递能力（复用 publisher 的 writer）。
// SASL/TLS 由 KAFKA_SASL_*/KAFKA_TLS* env 驱动（kafka_transport.go），误配返回 error。
func NewKafka(brokers []string, group string) (*KafkaPublisher, *KafkaConsumer, error) {
	sec, err := securityFromEnv()
	if err != nil {
		return nil, nil, fmt.Errorf("kafka 传输配置: %w", err)
	}
	w := &kafka.Writer{
		Addr:         kafka.TCP(brokers...),
		Balancer:     &kafka.Hash{}, // key（user_id）哈希分区 → 同用户事件有序
		RequiredAcks: kafka.RequireAll,
		Async:        false, // relay 需要确认投递后才能标记 published_at
		// kafka-go 默认不在 metadata 请求里置自动建主题标志，broker 端 auto.create 开着也不会生效
		AllowAutoTopicCreation: true,
	}
	// Transport 字段是接口类型：不能赋 typed nil（非 nil 接口包 nil 指针，
	// kafka-go 会在 RoundTrip 时空指针 panic），仅在确有 SASL/TLS 配置时设置
	if t := sec.transport(); t != nil {
		w.Transport = t
	}
	pub := &KafkaPublisher{w: w}
	return pub, &KafkaConsumer{brokers: brokers, group: group, dlq: pub, retryBase: 200 * time.Millisecond, dialer: sec.dialer()}, nil
}

func (p *KafkaPublisher) Publish(ctx context.Context, topic, key string, e Event) error {
	raw, err := json.Marshal(e)
	if err != nil {
		return fmt.Errorf("marshal event: %w", err)
	}
	return p.w.WriteMessages(ctx, kafka.Message{
		Topic: resolveTopic(topic), // 逻辑名 → 物理名（KAFKA_TOPIC_PREFIX）
		Key:   []byte(key),
		Value: raw,
		Time:  e.OccurredAt,
	})
}

func (p *KafkaPublisher) Close() error { return p.w.Close() }

// EnsureTopics 预创建主题（幂等：已存在跳过，分区/副本数取 broker 默认）。
// 背景：broker 开 auto.create 时，metadata 请求触发建主题与首个 produce 存在竞态
// （分区 leader 未就绪 → UnknownTopicOrPartition 直接失败），启动期显式预建可消除。
// topics 传逻辑名（如 AllTopicsWithDLQ() 的输出），物理名在此统一加前缀解析。
func EnsureTopics(ctx context.Context, brokers []string, topics ...string) error {
	sec, err := securityFromEnv()
	if err != nil {
		return fmt.Errorf("kafka 传输配置: %w", err)
	}
	cli := &kafka.Client{Addr: kafka.TCP(brokers...), Timeout: 10 * time.Second}
	// 同上：Client.Transport 是接口字段，typed nil 会导致运行时 panic，按需设置
	if t := sec.transport(); t != nil {
		cli.Transport = t
	}
	for _, logical := range topics {
		t := resolveTopic(logical)
		resp, err := cli.CreateTopics(ctx, &kafka.CreateTopicsRequest{
			Topics: []kafka.TopicConfig{{Topic: t, NumPartitions: -1, ReplicationFactor: -1}},
		})
		if err != nil {
			return fmt.Errorf("create topic %s: %w", t, err)
		}
		if err := resp.Errors[t]; err != nil && !errors.Is(err, kafka.TopicAlreadyExists) {
			return fmt.Errorf("create topic %s: %w", t, err)
		}
	}
	return nil
}

// handleMaxAttempts handler 原地重试上限（退避 200ms 起翻倍、封顶 5s，
// 约 40s）。超限后投死信主题；死信不可用则 Subscribe 返回错误——宁可进程退出
// 由重启重投，也不丢事件（offset 未提交）。
const handleMaxAttempts = 8

func (c *KafkaConsumer) Subscribe(ctx context.Context, topic string, h Handler) error {
	r := kafka.NewReader(kafka.ReaderConfig{
		Brokers: c.brokers,
		Topic:   resolveTopic(topic), // 逻辑名 → 物理名（KAFKA_TOPIC_PREFIX）
		GroupID: c.group,
		// 新消费组从最早位点开始：LastOffset 会丢掉「发布后~订阅建立前」窗口内的
		// 事件（outbox 已标 published 不会重投，事件就此丢失）。重复消费由消费方
		// 按 event_id 幂等兜底（processed_events，§5.3），重放历史是安全噪声。
		StartOffset: kafka.FirstOffset,
		MinBytes:    1,
		MaxBytes:    10 << 20,
		MaxWait:     500 * time.Millisecond,
		Dialer:      c.dialer, // nil = 默认 plaintext（SASL/TLS 见 kafka_transport.go）
	})
	defer r.Close()
	log.Printf("eventbus kafka: subscribe %s group=%s", topic, c.group)
	for {
		m, err := r.FetchMessage(ctx)
		if err != nil {
			return err // ctx 取消或 reader 关闭
		}
		var e Event
		if err := json.Unmarshal(m.Value, &e); err != nil {
			// 无法解析的事件与处理失败同走向：投 {topic}.dlq 死信后提交 offset，
			// 而不是静默跳过（原文封存在 payload，供人工排查）。
			if c.dlq == nil {
				log.Printf("eventbus kafka: 无法解析的事件（无死信配置，跳过） topic=%s offset=%d: %v", topic, m.Offset, err)
				_ = r.CommitMessages(ctx, m)
				continue
			}
			if derr := c.sendToDLQ(ctx, topic, string(m.Key), unparseableEvent(topic, m)); derr != nil {
				// 死信不可用：不提交 offset 直接退出，重启后重投（同 handleWithRetry 语义）
				return fmt.Errorf("无法解析事件且死信投递失败 topic=%s offset=%d: %w", topic, m.Offset, derr)
			}
			log.Printf("eventbus kafka: 消费死信 topic=%s offset=%d 无法解析已投递 %s.dlq: %v", topic, m.Offset, topic, err)
			if cerr := r.CommitMessages(ctx, m); cerr != nil {
				log.Printf("eventbus kafka: commit offset: %v", cerr)
			}
			continue
		}
		if err := c.handleWithRetry(ctx, topic, e, h); err != nil {
			// 原地重试超限且死信投递失败：不提交 offset 直接退出，
			// 重启/重平衡后从该位点重投，事件不丢。
			return fmt.Errorf("handle %s id=%s 超限且死信不可用: %w", topic, e.ID, err)
		}
		if err := r.CommitMessages(ctx, m); err != nil {
			log.Printf("eventbus kafka: commit offset: %v", err)
		}
	}
}

// unparseableEvent 把无法解析的原始消息封存成死信事件：payload 以 JSON 字符串
// 承载原文（直接放 RawMessage 会在死信投递二次序列化时再次失败），ID 用位点
// 信息便于定位排查。
func unparseableEvent(topic string, m kafka.Message) Event {
	rawPayload, _ := json.Marshal(string(m.Value))
	at := m.Time
	if at.IsZero() {
		at = time.Now()
	}
	return Event{
		ID:         fmt.Sprintf("unparseable-%s-%d-%d", topic, m.Partition, m.Offset),
		Type:       topic,
		OccurredAt: at,
		Payload:    rawPayload,
	}
}

// sendToDLQ 投递死信（含 broker 关 auto.create 的兜底预建，幂等；
// brokers 为空是单测场景，跳过预建）。
// topic 传逻辑名：物理死信名 {prefix}{topic}.dlq 由 EnsureTopics 与
// dlq.Publish 内部的 resolveTopic 统一加前缀，此处不得自行加（会双重前缀）。
func (c *KafkaConsumer) sendToDLQ(ctx context.Context, topic, key string, e Event) error {
	dlqTopic := topic + ".dlq"
	if len(c.brokers) > 0 {
		if err := EnsureTopics(ctx, c.brokers, dlqTopic); err != nil {
			log.Printf("eventbus kafka: 预建死信主题 %s 失败（仍尝试投递）: %v", dlqTopic, err)
		}
	}
	return c.dlq.Publish(ctx, dlqTopic, key, e)
}

// handleWithRetry 原地重试 handler（消费方幂等，重试安全）；
// 超限后投 {topic}.dlq 死信并视为已处理（提交 offset，不阻塞分区）。
// 注意：不能依赖「失败不提交、继续 fetch 下一条」——Kafka offset 提交是累积语义，
// 后续消息的成功提交会覆盖失败消息的位点，事件就此丢失。
func (c *KafkaConsumer) handleWithRetry(ctx context.Context, topic string, e Event, h Handler) error {
	backoff := c.retryBase
	if backoff <= 0 {
		backoff = 200 * time.Millisecond
	}
	var err error
	for attempt := 1; attempt <= handleMaxAttempts; attempt++ {
		if err = h(ctx, e); err == nil {
			return nil
		}
		log.Printf("eventbus kafka: handle %s id=%s 第 %d/%d 次失败: %v", topic, e.ID, attempt, handleMaxAttempts, err)
		if attempt == handleMaxAttempts {
			break // 最后一次失败后不再空等，直接进死信
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		// 退避加 jitter（0.5x~1.0x）：多分区/多实例同时失败时不加抖动会同步重试，
		// 形成对下游的惊群冲击
		case <-time.After(time.Duration(float64(backoff) * (0.5 + rand.Float64()/2))):
		}
		backoff *= 2
		if backoff > 5*time.Second {
			backoff = 5 * time.Second
		}
	}
	if c.dlq == nil {
		return err
	}
	if derr := c.sendToDLQ(ctx, topic, e.ID, e); derr != nil {
		return errors.Join(err, fmt.Errorf("dlq publish: %w", derr))
	}
	// 死信告警：日志关键字「消费死信」，运维巡检出口（与判分死信一致）
	log.Printf("eventbus kafka: 消费死信 topic=%s id=%s 已投递 %s.dlq（最终错误: %v）", topic, e.ID, topic, err)
	return nil
}

// Close 级联关闭内部 DLQ publisher 的 writer：NewConsumerFromEnv 场景下 writer 由
// consumer 独占创建、无其他持有者，不关会泄漏连接池。NewKafka 场景与返回的 publisher
// 共享同一 writer，kafka.Writer.Close 幂等（重复关闭安全），两侧都 defer Close 无妨。
func (c *KafkaConsumer) Close() error {
	if p, ok := c.dlq.(*KafkaPublisher); ok {
		return p.Close()
	}
	return nil
}
