// Package eventbus 事件总线抽象（ARCHITECTURE.md §5.2/§5.3）。
// 生产者经 outbox 表 + relay 投递 Kafka；消费者直接订阅 Kafka。
// KAFKA_BROKERS 为空时使用 Noop 实现（仅记日志）——本地无 Kafka 也能跑全部服务；
// 私有化场景可降级为表队列（§12）。
//
// KAFKA_TOPIC_PREFIX：多环境共享同一 broker 时的 topic 空间隔离前缀（如 devstack
// 用 "dev."）。非空时 Publish/Subscribe/EnsureTopics/死信投递的物理 topic 名统一
// 加前缀（逻辑名不变，见 resolveTopic）；空 = 现状（生产与冒烟测试默认不带）。
package eventbus

import (
	"context"
	"encoding/json"
	"log"
	"os"
	"strings"
	"time"

	"github.com/google/uuid"
)

// Topic 清单（§5.2）。
const (
	TopicMistakeCreated    = "mistake.created"    // mistake-svc → ocr-svc
	TopicMistakeRecognized = "mistake.recognized" // ocr-svc → mistake-svc, notification-svc
	TopicMistakeConfirmed  = "mistake.confirmed"  // mistake-svc → review-svc（OCR 确认建复习计划）
	// 归档/取消归档（状态确实变化时才发）：当前消费方一律查询时 join 过滤，无需订阅；
	// 事件供后续物化/通知类消费方（载荷 mistake_id/user_id/archived）。
	TopicMistakeArchived     = "mistake.archived"     // mistake-svc → （预留）
	TopicMistakeUnarchived   = "mistake.unarchived"   // mistake-svc → （预留）
	TopicReviewCompleted     = "review.completed"     // review-svc → stats-svc
	TopicPracticeGraded      = "practice.graded"      // practice-svc → review-svc（回灌）, stats-svc
	TopicGenerationCompleted = "generation.completed" // practice-svc → notification-svc
	// practice-svc 自产自消的实时触发事件（生产：gRPC server 同事务 outbox；消费：本服务后台 worker）：
	// 事件到达即触发一次批处理 tick，30s 轮询仅作兜底，纯轮询链路（未配置 Kafka）不受影响。
	TopicGenerationRequested = "generation.requested" // practice-svc → practice-svc 生成 worker（组卷落任务后触发生成）
	TopicGradingRequested    = "grading.requested"    // practice-svc → practice-svc 判分 grader（交卷含主观题时触发判分）
	TopicUserDeleted         = "user.deleted"         // user-svc → org-svc（注销账号：班级成员关系挂起，冷静期满后清除）
	TopicUserRestored        = "user.restored"        // user-svc → org-svc（冷静期内恢复账号：解除挂起）
	// org-svc → notification-svc 作业提醒（每个收件人一条事件；载荷见 assignment.go）。
	TopicAssignmentAssigned   = "assignment.assigned"    // 新作业（派发成功）→ 学生
	TopicAssignmentDueSoon    = "assignment.due_soon"    // 截止前约 24h 且未完成 → 学生
	TopicAssignmentDueSummary = "assignment.due_summary" // 截止后完成情况汇总 → 布置作业的教师
	TopicAssignmentNudge      = "assignment.nudge"       // 教师一键催交 → 未完成的学生
)

// AllTopics 全部业务主题，供启动期预建（EnsureTopics）。
func AllTopics() []string {
	return []string{
		TopicMistakeCreated, TopicMistakeRecognized, TopicMistakeConfirmed,
		TopicMistakeArchived, TopicMistakeUnarchived,
		TopicReviewCompleted, TopicPracticeGraded, TopicGenerationCompleted,
		TopicGenerationRequested, TopicGradingRequested, TopicUserDeleted, TopicUserRestored,
		TopicAssignmentAssigned, TopicAssignmentDueSoon, TopicAssignmentDueSummary, TopicAssignmentNudge,
	}
}

// AllTopicsWithDLQ 业务主题 + 各自死信主题（消费失败超限的终点，§5.2）。
// broker 关 auto.create 时死信投递会因主题不存在失败，启动期一并预建。
// 返回的是逻辑名（不含 KAFKA_TOPIC_PREFIX），物理名由 EnsureTopics 预建时解析。
func AllTopicsWithDLQ() []string {
	base := AllTopics()
	out := make([]string, 0, len(base)*2)
	for _, t := range base {
		out = append(out, t, t+".dlq")
	}
	return out
}

// resolveTopic 逻辑 topic 名 → broker 物理名：统一加 KAFKA_TOPIC_PREFIX 前缀
// （空 = 无前缀，生产与冒烟默认；devstack 设 "dev."）。这是唯一的加前缀点——
// Publish / Subscribe / EnsureTopics 及死信派生（{topic}.dlq 经 Publish 与
// EnsureTopics 时同样过此函数）都经它解析，保证同一进程内发/订阅落在同一
// 物理 topic 空间。outbox_events 表存的是逻辑名（event_type），前缀只在
// relay 投递 Kafka 的 publisher 侧生效，存量行无需迁移。
func resolveTopic(topic string) string {
	if p := strings.TrimSpace(os.Getenv("KAFKA_TOPIC_PREFIX")); p != "" {
		return p + topic
	}
	return topic
}

// Event 统一事件信封。
type Event struct {
	ID         string          `json:"event_id"`   // 幂等键，消费方按此去重
	Type       string          `json:"event_type"` // 即 topic 名
	OccurredAt time.Time       `json:"occurred_at"`
	TraceID    string          `json:"trace_id,omitempty"`
	Payload    json.RawMessage `json:"payload"`
}

// NewEvent 构造事件（ID 自动生成）。
func NewEvent(eventType string, payload any) (Event, error) {
	raw, err := json.Marshal(payload)
	if err != nil {
		return Event{}, err
	}
	return Event{
		ID:         uuid.NewString(),
		Type:       eventType,
		OccurredAt: time.Now(),
		Payload:    raw,
	}, nil
}

// DecodePayload 反序列化事件载荷。
func (e Event) DecodePayload(v any) error {
	return json.Unmarshal(e.Payload, v)
}

// Publisher 事件生产（写入 outbox，由 relay 异步投递）。
type Publisher interface {
	Publish(ctx context.Context, topic, key string, e Event) error
}

// Handler 事件处理器。返回 nil = 消费成功（提交 offset）；返回错误 = 原地重试
// （Kafka 实现：退避重投至上限后投 {topic}.dlq 死信；死信不可用时 Subscribe 返回
// 错误、offset 不提交，重启后从该位点重投——任何路径都不丢事件）。
type Handler func(ctx context.Context, e Event) error

// Consumer 事件订阅。
type Consumer interface {
	// Subscribe 阻塞消费指定 topic，直到 ctx 取消。handler 失败的处理语义见 Handler。
	Subscribe(ctx context.Context, topic string, h Handler) error
	Close() error
}

// ---- Noop 实现（KAFKA_BROKERS 未配置时） ----

type NoopPublisher struct{}

func (NoopPublisher) Publish(_ context.Context, topic, _ string, e Event) error {
	log.Printf("eventbus noop: publish %s id=%s", topic, e.ID)
	return nil
}

type NoopConsumer struct{}

func (NoopConsumer) Subscribe(ctx context.Context, topic string, _ Handler) error {
	log.Printf("eventbus noop: subscribe %s（Kafka 未配置，事件仅日志）", topic)
	<-ctx.Done()
	return nil
}

func (NoopConsumer) Close() error { return nil }

// ---- 环境构造辅助（各服务 main.go 统一入口） ----

// NewConsumerFromEnv 按 KAFKA_BROKERS 构造消费者；未配置返回 Noop（服务照常启动，事件不消费）。
// group 用服务名（如 "review-svc"）。
// fail-open 是既定取舍（本地无 Kafka 也能跑），但非 dev 环境（APP_ENV 非
// dev/development/local/空）漏配 KAFKA_BROKERS 几乎必然是误配，打醒目告警。
// SASL/TLS 误配属于安全配置错误，直接 fatal（fail-closed，不静默降级明文）。
func NewConsumerFromEnv(group string) Consumer {
	brokers := brokersFromEnv()
	if len(brokers) == 0 {
		if !isDevEnv() {
			log.Printf("eventbus: ⚠️⚠️⚠️ KAFKA_BROKERS 未配置，%s 事件总线降级为 Noop（仅记日志），事件不会投递也不会消费——非 dev 环境这几乎必然是漏配！⚠️⚠️⚠️", group)
		}
		return NoopConsumer{}
	}
	_, c, err := NewKafka(brokers, group)
	if err != nil {
		log.Fatalf("eventbus: kafka 传输配置错误（KAFKA_SASL_*/KAFKA_TLS*）: %v", err)
	}
	return c
}

// isDevEnv APP_ENV 为空或 dev/development/local 视为开发模式；其余取值
// （prod/staging/...）视为非 dev，触发缺配告警。
func isDevEnv() bool {
	switch strings.ToLower(strings.TrimSpace(os.Getenv("APP_ENV"))) {
	case "", "dev", "development", "local":
		return true
	}
	return false
}

func brokersFromEnv() []string {
	raw := strings.TrimSpace(os.Getenv("KAFKA_BROKERS"))
	if raw == "" {
		return nil
	}
	return strings.Split(raw, ",")
}
