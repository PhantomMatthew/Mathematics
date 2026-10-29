// 事件消费：mistake.confirmed（建复习计划）与 practice.graded（判分回灌，§8.4）。
// 幂等：processed_events（consumer='review-svc'），与业务写库同事务（§5.3）。
// handler 返回 nil = 提交 offset；返回错误 = 不提交，Kafka 重投。
package server

import (
	"context"
	"errors"
	"fmt"
	"log"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/review/internal/repo/sqlcdb"
)

// EventHandler 订阅事件并复用 RPC 同源的内部逻辑。
type EventHandler struct {
	pool     *pgxpool.Pool
	reminder ReminderPusher // 复习提醒入队（默认 Noop，cmd 按 REDIS_ADDR 注入）
}

// WithEventReminderPusher 注入复习提醒入队器（nil 时保持 Noop）。
func WithEventReminderPusher(p ReminderPusher) func(*EventHandler) {
	return func(h *EventHandler) {
		if p != nil {
			h.reminder = p
		}
	}
}

func NewEventHandler(pool *pgxpool.Pool, opts ...func(*EventHandler)) *EventHandler {
	h := &EventHandler{pool: pool, reminder: NoopReminderPusher{}}
	for _, o := range opts {
		o(h)
	}
	return h
}

// mistake.confirmed 载荷（user_id 契约已验证：review_plans 幂等键必需）。
type mistakeConfirmedPayload struct {
	MistakeID string `json:"mistake_id"`
	UserID    string `json:"user_id"`
}

// HandleMistakeConfirmed 错题确认 → 创建复习计划（与 CreatePlan RPC 同逻辑）。
// user_id 是 review_plans (user_id, mistake_id) 幂等键的必需字段；缺失时返回错误
// 让事件重试（防御历史/异常事件，正常情况下 mistake-svc 必带）。
func (h *EventHandler) HandleMistakeConfirmed(ctx context.Context, e eventbus.Event) error {
	var p mistakeConfirmedPayload
	if err := e.DecodePayload(&p); err != nil {
		log.Printf("review-svc: mistake.confirmed 载荷无法解析（跳过） id=%s: %v", e.ID, err)
		return nil // 毒消息：重试也不会成功，直接 ack
	}
	if p.UserID == "" {
		return fmt.Errorf("mistake.confirmed id=%s payload 缺 user_id（防御：发布契约必带，缺失即重投）", e.ID)
	}
	uid, err := uuid.Parse(p.UserID)
	if err != nil {
		log.Printf("review-svc: mistake.confirmed user_id 非法（跳过） id=%s", e.ID)
		return nil
	}
	mistakeID, err := uuid.Parse(p.MistakeID)
	if err != nil {
		log.Printf("review-svc: mistake.confirmed mistake_id 非法（跳过） id=%s", e.ID)
		return nil
	}
	eventID, err := uuid.Parse(e.ID)
	if err != nil {
		log.Printf("review-svc: mistake.confirmed event_id 非 UUID（跳过） id=%s", e.ID)
		return nil
	}

	q := sqlcdb.New(h.pool)
	if _, err := q.GetProcessedEvent(ctx, eventID); err == nil {
		return nil // 幂等命中
	}

	tx, err := h.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("begin tx: %w", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)

	plan, err := createPlanForMistake(ctx, tq, uid, mistakeID)
	if err != nil {
		return fmt.Errorf("create plan: %w", err)
	}
	if _, err := tq.InsertProcessedEvent(ctx, eventID); errors.Is(err, pgx.ErrNoRows) {
		return nil // 并发双通道幂等命中（ON CONFLICT 无行返回），回滚跳过
	} else if err != nil {
		return fmt.Errorf("mark processed: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return err
	}
	// 提交成功后入队复习提醒（入队失败不影响事件 ack，提醒可丢失）
	pushReminder(ctx, h.reminder, plan.ID, uid, plan.NextReviewAt)
	return nil
}

// practice.graded 载荷（practice-svc 发布）。
type practiceGradedPayload struct {
	MistakeID  string   `json:"mistake_id"`
	UserID     string   `json:"user_id"`
	IsCorrect  bool     `json:"is_correct"`
	ScoreRatio *float64 `json:"score_ratio,omitempty"` // 部分分判分才有
	AttemptID  string   `json:"attempt_id"`
}

// HandlePracticeGraded 判分回灌掌握度（与 ApplyPracticeResult RPC 同逻辑）。
// 幂等键为 attempt_id（一次作答只回灌一次，事件重投/重发均去重）。
func (h *EventHandler) HandlePracticeGraded(ctx context.Context, e eventbus.Event) error {
	var p practiceGradedPayload
	if err := e.DecodePayload(&p); err != nil {
		log.Printf("review-svc: practice.graded 载荷无法解析（跳过） id=%s: %v", e.ID, err)
		return nil
	}
	uid, err1 := uuid.Parse(p.UserID)
	mistakeID, err2 := uuid.Parse(p.MistakeID)
	attemptID, err3 := uuid.Parse(p.AttemptID)
	if err := errors.Join(err1, err2, err3); err != nil {
		log.Printf("review-svc: practice.graded 载荷字段非法（跳过） id=%s: %v", e.ID, err)
		return nil
	}

	// plan 不存在（如事件乱序先于 mistake.confirmed 到达）返回错误重投
	plan, err := applyPracticeResult(ctx, h.pool, uid, mistakeID, attemptID, passedForReview(p.IsCorrect, p.ScoreRatio))
	if err != nil {
		return fmt.Errorf("apply practice result: %w", err)
	}
	// 判分回灌改了 next_review_at，提醒重排
	pushReminder(ctx, h.reminder, plan.ID, uid, plan.NextReviewAt)
	return nil
}
