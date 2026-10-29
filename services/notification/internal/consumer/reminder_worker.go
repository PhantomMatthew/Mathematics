// 复习提醒后台 worker：轮询 Redis 延迟队列（pkg/delayqueue，review-svc 生产），
// 到期 → Provider 推送「你有错题到复习时间了」。
// 与 Kafka 事件消费者不同：PopDue 返回即认领（at-most-once，见 pkg/delayqueue 包注释），
// 不需要 processed_events 幂等表；投递失败不重投（提醒可丢失，今日复习队列兜底）。
package consumer

import (
	"context"
	"encoding/json"
	"log"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/delayqueue"
	"github.com/phantommatthew/mathematics/services/notification/internal/policy"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
)

// reminderPayload 延迟队列消息载荷（与 review-svc server.ReminderPayload 保持一致）。
type reminderPayload struct {
	PlanID       string    `json:"plan_id"`
	UserID       string    `json:"user_id"`
	NextReviewAt time.Time `json:"next_review_at"`
}

// duePopper 延迟队列抽象：*delayqueue.Queue 满足；单元测试用 fake。
type duePopper interface {
	PopDue(ctx context.Context, now time.Time, limit int) ([]delayqueue.Message, error)
}

// deliverFunc 投递抽象：生产实现查 push_tokens 逐台推送（server.DeliverPushToUser）；
// 测试可注入绕过 PG 直连 Provider 的实现。
type deliverFunc func(ctx context.Context, uid uuid.UUID, title, body string, data map[string]string) (delivered, failed int32, err error)

// ReminderWorker 复习提醒轮询 worker。
type ReminderWorker struct {
	queue    duePopper
	deliver  deliverFunc
	inactive func(ctx context.Context, planID string) bool
	interval time.Duration
	batch    int
}

// NewReminderWorker 构造 worker：默认每 2s 轮询一次、每批最多认领 50 条。
// queue 传 *delayqueue.Queue（duePopper 为测试抽象）。
func NewReminderWorker(pool *pgxpool.Pool, provider server.Provider, queue duePopper, opts ...func(*ReminderWorker)) *ReminderWorker {
	if provider == nil {
		provider = server.NewMockProvider()
	}
	w := &ReminderWorker{
		queue:    queue,
		interval: 2 * time.Second,
		batch:    50,
	}
	if pool != nil {
		w.inactive = func(ctx context.Context, planID string) bool {
			id, err := uuid.Parse(planID)
			if err != nil {
				return false
			}
			// 计划对应错题已归档/已软删 → 不提醒；查询失败按「提醒」放行（提醒宁多勿漏）
			var inactive bool
			err = pool.QueryRow(ctx,
				`SELECT EXISTS (SELECT 1 FROM review_plans rp JOIN mistakes m ON m.id = rp.mistake_id
				                WHERE rp.id = $1 AND (m.archived_at IS NOT NULL OR m.deleted_at IS NOT NULL))`, id).Scan(&inactive)
			return err == nil && inactive
		}
	}
	w.deliver = func(ctx context.Context, uid uuid.UUID, title, body string, data map[string]string) (int32, int32, error) {
		return server.Dispatch(ctx, pool, provider, uid, policy.CategoryOf(policy.TypeReviewReminder), time.Time{}, title, body, data, nowFn())
	}
	for _, o := range opts {
		o(w)
	}
	return w
}

// WithReminderInterval 覆盖轮询间隔（测试用）。
func WithReminderInterval(d time.Duration) func(*ReminderWorker) {
	return func(w *ReminderWorker) {
		if d > 0 {
			w.interval = d
		}
	}
}

// WithReminderDeliverer 覆盖投递实现（测试注入，绕过 PG push_tokens 查询）。
func WithReminderDeliverer(fn deliverFunc) func(*ReminderWorker) {
	return func(w *ReminderWorker) {
		if fn != nil {
			w.deliver = fn
		}
	}
}

// Run 阻塞轮询直到 ctx 取消；单次 tick 出错仅记日志，下轮继续。
func (w *ReminderWorker) Run(ctx context.Context) {
	ticker := time.NewTicker(w.interval)
	defer ticker.Stop()
	for {
		if err := w.Tick(ctx); err != nil && ctx.Err() == nil {
			log.Printf("notification reminder worker: tick 失败: %v", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

// Tick 单轮处理：认领到期消息 → 逐条解析载荷并推送。
// 坏消息（载荷/user_id 无法解析）记日志后丢弃——消息已认领，重试无意义。
func (w *ReminderWorker) Tick(ctx context.Context) error {
	msgs, err := w.queue.PopDue(ctx, time.Now(), w.batch)
	if err != nil {
		return err
	}
	for _, m := range msgs {
		var p reminderPayload
		if err := json.Unmarshal(m.Payload, &p); err != nil {
			log.Printf("notification reminder worker: 载荷无法解析（丢弃） member=%s: %v", m.Member, err)
			continue
		}
		uid, err := uuid.Parse(p.UserID)
		if err != nil {
			log.Printf("notification reminder worker: user_id 非法（丢弃） member=%s user_id=%q", m.Member, p.UserID)
			continue
		}
		if w.inactive != nil && w.inactive(ctx, p.PlanID) {
			continue
		}
		_, failed, err := w.deliver(ctx, uid,
			"复习提醒", "你有错题到复习时间了",
			map[string]string{"route": "/review/today", "plan_id": p.PlanID})
		if err != nil {
			// 已认领不重投：仅记日志（提醒可丢失，见文件头注释）
			log.Printf("notification reminder worker: 投递失败（不重投） plan=%s: %v", p.PlanID, err)
			continue
		}
		if failed > 0 {
			log.Printf("notification reminder worker: 部分设备投递失败 plan=%s failed=%d", p.PlanID, failed)
		}
	}
	return nil
}
