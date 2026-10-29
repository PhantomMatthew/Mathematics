// Package consumer notification-svc 事件消费（ARCHITECTURE.md §5.2/§5.4）：
//   - mistake.recognized（ocr-svc）→ 推送「错题识别完成，快去确认」
//   - generation.completed（practice-svc）→ 推送「你的举一反三练习卷已备好，共 N 题」
//
// 幂等：processed_events(event_id, consumer='notification-svc') 去重，
// 重复事件直接返回成功（§5.3 at-least-once 语义）。
package consumer

import (
	"context"
	"fmt"
	"log"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/notification/internal/policy"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
)

// Name 消费组 / processed_events.consumer 标识。
const Name = "notification-svc"

type Consumer struct {
	pool     *pgxpool.Pool
	provider server.Provider
}

func New(pool *pgxpool.Pool, provider server.Provider) *Consumer {
	if provider == nil {
		provider = server.NewMockProvider()
	}
	return &Consumer{pool: pool, provider: provider}
}

// mistake.recognized 载荷。user_id 为推送目标，生产方（ocr-svc）必须携带。
type mistakeRecognizedPayload struct {
	MistakeID string `json:"mistake_id"`
	UserID    string `json:"user_id"`
}

// generation.completed 载荷。user_id 为推送目标，生产方（practice-svc）必须携带。
type generationCompletedPayload struct {
	SetID      string `json:"set_id"`
	TotalCount int    `json:"total_count"`
	UserID     string `json:"user_id"`
}

// HandleMistakeRecognized 错题识别完成 → 提醒用户去确认。
func (c *Consumer) HandleMistakeRecognized(ctx context.Context, e eventbus.Event) error {
	var p mistakeRecognizedPayload
	if err := e.DecodePayload(&p); err != nil {
		return fmt.Errorf("decode %s payload: %w", e.Type, err)
	}
	uid, err := payloadUserID(e, p.UserID)
	if err != nil {
		return err
	}
	if _, err := uuid.Parse(p.MistakeID); err != nil {
		return fmt.Errorf("%s id=%s: invalid mistake_id %q", e.Type, e.ID, p.MistakeID)
	}
	return c.deliver(ctx, e, uid, policy.CategoryOf(e.Type), time.Time{},
		"错题识别完成", "错题识别完成，快去确认",
		map[string]string{"route": "/mistakes/" + p.MistakeID})
}

// HandleGenerationCompleted 举一反三练习卷生成完成 → 提醒用户开练。
func (c *Consumer) HandleGenerationCompleted(ctx context.Context, e eventbus.Event) error {
	var p generationCompletedPayload
	if err := e.DecodePayload(&p); err != nil {
		return fmt.Errorf("decode %s payload: %w", e.Type, err)
	}
	uid, err := payloadUserID(e, p.UserID)
	if err != nil {
		return err
	}
	if _, err := uuid.Parse(p.SetID); err != nil {
		return fmt.Errorf("%s id=%s: invalid set_id %q", e.Type, e.ID, p.SetID)
	}
	return c.deliver(ctx, e, uid, policy.CategoryOf(e.Type), time.Time{},
		"练习卷已备好", fmt.Sprintf("你的举一反三练习卷已备好，共 %d 题", p.TotalCount),
		map[string]string{"route": "/practice/sets/" + p.SetID})
}

// deliver 幂等投递。事务内只落 processed_events 去重标记，推送挪到 commit 成功后：
// 推送是外部 I/O（可能秒级），留在事务内会拉长行锁/连接占用，provider 慢调用还会
// 拖累 Kafka 消费位点提交节奏。
// 取舍：commit 后推送失败没有事务回滚兜底——全部设备投递失败时 best-effort 删除
// 去重标记并返回错误，让 Kafka 重投后真正重试推送；若进程在 commit 与删标记之间
// 崩溃，该事件的推送丢失（窗口极小，接受：推送仅作提醒，用户打开 App 仍可见内容）。
// 部分设备失败照旧记日志接受（单台设备令牌失效不应阻塞事件，与 SendPush 补偿通道
// 语义一致）。
func (c *Consumer) deliver(ctx context.Context, e eventbus.Event, uid uuid.UUID, cat policy.Category, expiresAt time.Time, title, body string, data map[string]string) error {
	eventID, err := uuid.Parse(e.ID)
	if err != nil {
		return fmt.Errorf("%s: invalid event_id %q", e.Type, e.ID)
	}

	tx, err := c.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("begin tx: %w", err)
	}
	tag, err := tx.Exec(ctx,
		`INSERT INTO processed_events (event_id, consumer) VALUES ($1, $2) ON CONFLICT (event_id) DO NOTHING`,
		eventID, Name)
	if err != nil {
		tx.Rollback(ctx)
		return fmt.Errorf("mark processed event: %w", err)
	}
	if tag.RowsAffected() == 0 {
		tx.Rollback(ctx)
		return nil // 重复事件：已处理过，直接成功
	}

	// 偏好检查与去重标记同事务：丢弃 = 标记已处理（不重试）；延后 = 标记 + 延后记录原子落库
	deleted, err := policy.AccountDeleted(ctx, tx, uid)
	if err != nil {
		tx.Rollback(ctx)
		return fmt.Errorf("check account state: %w", err)
	}
	prefs, _, err := policy.Load(ctx, tx, uid)
	if err != nil {
		tx.Rollback(ctx)
		return fmt.Errorf("load notification preferences: %w", err)
	}
	d := prefs.Decide(cat, nowFn(), expiresAt)
	if deleted {
		d = policy.Decision{Action: policy.Drop, Reason: policy.ReasonAccountDeleted}
	}
	switch d.Action {
	case policy.Drop:
		log.Printf("notification dropped: event=%s type=%s user=%s category=%s reason=%s", e.ID, e.Type, uid, cat, d.Reason)
	case policy.Defer:
		if err := policy.Enqueue(ctx, tx, uid, cat, title, body, data, d.DeliverAt, expiresAt); err != nil {
			tx.Rollback(ctx)
			return fmt.Errorf("defer notification: %w", err)
		}
		log.Printf("notification deferred: event=%s type=%s user=%s category=%s until=%s reason=%s",
			e.ID, e.Type, uid, cat, d.DeliverAt.UTC().Format(time.RFC3339), d.Reason)
	}
	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("commit: %w", err)
	}
	if d.Action != policy.Send {
		return nil
	}

	// commit 成功后才推送（去重标记已落库；失败处理见函数注释的取舍说明）
	delivered, failed, err := server.DeliverPushToUser(ctx, c.pool, c.provider, uid, title, body, data)
	if err != nil {
		return fmt.Errorf("deliver push: %w", err)
	}
	if failed > 0 && delivered == 0 {
		// 全失败：best-effort 删去重标记让重投重试；删失败只记日志（重投会命中
		// 幂等标记吞掉推送，退化为 commit 后崩溃的丢失语义，可接受）
		if _, derr := c.pool.Exec(ctx,
			`DELETE FROM processed_events WHERE event_id = $1 AND consumer = $2`, eventID, Name); derr != nil {
			log.Printf("notification consumer: %s id=%s 删去重标记失败（重投将被幂等吞掉）: %v", e.Type, e.ID, derr)
		}
		return fmt.Errorf("%s id=%s: provider 全部 %d 台设备投递失败（将重投）", e.Type, e.ID, failed)
	}

	if failed > 0 {
		log.Printf("notification consumer: %s id=%s 部分投递失败 delivered=%d failed=%d", e.Type, e.ID, delivered, failed)
	}
	return nil
}

// payloadUserID 提取推送目标用户。payload 缺 user_id 是生产方契约缺陷：
// 返回错误让事件重投（kafka 不提交 offset），待生产方修复后自愈。
func payloadUserID(e eventbus.Event, raw string) (uuid.UUID, error) {
	if raw == "" {
		return uuid.Nil, fmt.Errorf("%s id=%s: payload 缺少 user_id（需生产方补字段），无法确定推送目标", e.Type, e.ID)
	}
	uid, err := uuid.Parse(raw)
	if err != nil {
		return uuid.Nil, fmt.Errorf("%s id=%s: invalid user_id %q", e.Type, e.ID, raw)
	}
	return uid, nil
}
