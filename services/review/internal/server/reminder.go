// 复习提醒入队：计划创建/改期后把 (plan_id, user_id, next_review_at)
// Push 进 Redis 延迟队列（pkg/delayqueue），由 notification-svc 到期推送。
// 默认 Noop（REDIS_ADDR 未配置时）；入队失败仅记日志不影响主流程——
// 提醒可丢失，今日复习队列（GetTodayQueue）是天然兜底。
package server

import (
	"context"
	"encoding/json"
	"log"
	"time"

	"github.com/google/uuid"
)

// ReminderPusher 复习提醒入队抽象（cmd 按 REDIS_ADDR 注入 Redis 实现或 Noop）。
type ReminderPusher interface {
	PushReminder(ctx context.Context, planID, userID uuid.UUID, nextReviewAt time.Time) error
}

// NoopReminderPusher 默认实现：什么都不做（未配置 Redis 时服务照常运行）。
type NoopReminderPusher struct{}

func (NoopReminderPusher) PushReminder(context.Context, uuid.UUID, uuid.UUID, time.Time) error {
	return nil
}

// ReminderPayload 延迟队列消息载荷（notification-svc 复习提醒 worker 按此解析，两侧保持一致）。
type ReminderPayload struct {
	PlanID       string    `json:"plan_id"`
	UserID       string    `json:"user_id"`
	NextReviewAt time.Time `json:"next_review_at"`
}

// pusherQueue 延迟队列抽象：*delayqueue.Queue 满足；测试用记录型 fake。
type pusherQueue interface {
	Push(ctx context.Context, member string, at time.Time, payload []byte) error
}

type redisReminderPusher struct {
	q pusherQueue
}

// NewRedisReminderPusher 以延迟队列构造提醒推送器。
// member = plan_id：同一计划重复 Push 天然覆盖（重排语义），正好承载复习改期。
func NewRedisReminderPusher(q pusherQueue) ReminderPusher {
	return &redisReminderPusher{q: q}
}

func (p *redisReminderPusher) PushReminder(ctx context.Context, planID, userID uuid.UUID, nextReviewAt time.Time) error {
	payload, err := json.Marshal(ReminderPayload{
		PlanID:       planID.String(),
		UserID:       userID.String(),
		NextReviewAt: nextReviewAt,
	})
	if err != nil {
		return err
	}
	return p.q.Push(ctx, planID.String(), nextReviewAt, payload)
}

// pushReminder 尽力入队：失败仅记日志，不影响 RPC/事件主流程（提醒可丢失，今日队列兜底）。
func pushReminder(ctx context.Context, p ReminderPusher, planID, uid uuid.UUID, nextReviewAt time.Time) {
	if p == nil {
		return
	}
	if err := p.PushReminder(ctx, planID, uid, nextReviewAt); err != nil {
		log.Printf("review-svc: 复习提醒入队失败（已忽略） plan=%s: %v", planID, err)
	}
}
