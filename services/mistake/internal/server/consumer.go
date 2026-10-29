package server

// mistake.recognized 事件消费（ocr-svc → mistake-svc，ARCHITECTURE.md §5.4）：
// 回写识别内容 + 状态推进 DONE + AI 推荐知识点，落库逻辑与 ApplyOcrResult RPC 共用。
// 幂等：processed_events 按 event_id 去重（consumer='mistake-svc'），重复事件直接返回成功。

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/mistake/internal/repo/sqlcdb"
)

// recognizedPayload mistake.recognized 事件载荷。
// user_id 供 notification-svc 确定推送目标（消费方忽略多余字段）。
type recognizedPayload struct {
	MistakeID      string          `json:"mistake_id"`
	UserID         string          `json:"user_id,omitempty"`
	Recognized     json.RawMessage `json:"recognized"` // commonv1.ProblemContent JSON
	SuggestedKpIDs []int64         `json:"suggested_kp_ids"`
}

// RecognizedConsumer 处理 mistake.recognized。Handle 匹配 eventbus.Handler 签名。
type RecognizedConsumer struct {
	pool *pgxpool.Pool
}

func NewRecognizedConsumer(pool *pgxpool.Pool) *RecognizedConsumer {
	return &RecognizedConsumer{pool: pool}
}

// Handle 返回 nil = 消费成功（提交 offset）；返回错误 = 重投。
// 已处理过的重复事件返回 nil（at-least-once 语义下的去重，§5.3）。
func (c *RecognizedConsumer) Handle(ctx context.Context, e eventbus.Event) error {
	eventID, err := uuid.Parse(e.ID)
	if err != nil {
		// 无法解析的幂等键永远不可能成功，丢弃避免无限重投
		return nil
	}
	var p recognizedPayload
	if err := e.DecodePayload(&p); err != nil {
		return fmt.Errorf("decode payload: %w", err)
	}
	mistakeID, err := uuid.Parse(p.MistakeID)
	if err != nil {
		return fmt.Errorf("invalid mistake_id: %w", err)
	}
	if len(p.Recognized) == 0 {
		return fmt.Errorf("recognized content required")
	}

	q := sqlcdb.New(c.pool)
	if _, err := q.GetProcessedEvent(ctx, eventID); err == nil {
		return nil // 幂等命中：重复事件直接成功
	}

	// 事件路径无用户上下文，按 mistake_id 反查属主（ConfirmMistakeOcr 需 user_id）
	uid, err := q.GetMistakeUserID(ctx, mistakeID)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil // 错题不存在（如已物理删除）：无可回写，视为消费完成
	}
	if err != nil {
		return fmt.Errorf("load owner: %w", err)
	}

	tx, err := c.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("begin tx: %w", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)

	if _, _, err := applyOcrResult(ctx, tq, uid, mistakeID, p.Recognized, p.SuggestedKpIDs); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return nil // 并发下错题被删：视为消费完成
		}
		return fmt.Errorf("apply ocr result: %w", err)
	}
	if err := tq.InsertProcessedEvent(ctx, eventID); err != nil {
		return fmt.Errorf("mark processed: %w", err)
	}
	return tx.Commit(ctx)
}
