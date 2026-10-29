// Package consumer 消费 mistake.created 事件：为带图错题生成 OCR 任务（ARCHITECTURE.md §5.2）。
// 幂等：processed_events（event_id + consumer）去重，重复事件直接返回成功（§5.3）。
package consumer

import (
	"context"
	"errors"
	"log"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
)

// Name processed_events.consumer 取值（消费组同名）。
const Name = "ocr-svc"

// MistakeCreatedPayload mistake.created 事件载荷（mistake-svc 发布）。
// user_id 事件契约必带：写入 ocr_tasks.user_id 冗余列（000009），worker 据此向 mistake-svc 转发身份。
type MistakeCreatedPayload struct {
	MistakeID string `json:"mistake_id"`
	UserID    string `json:"user_id"`
	ImageURL  string `json:"image_url"`
	SubjectID int32  `json:"subject_id"`
}

type Consumer struct {
	pool *pgxpool.Pool
}

func New(pool *pgxpool.Pool) *Consumer {
	return &Consumer{pool: pool}
}

// HandleMistakeCreated 事件处理器：image_url 非空时建 PENDING 任务，worker 轮询执行。
// 返回 nil = 消费成功（提交 offset）；返回错误 = Kafka 重投。
// 坏消息（载荷无法解析 / mistake_id 非法）记日志并返回成功——重投无意义。
func (c *Consumer) HandleMistakeCreated(ctx context.Context, e eventbus.Event) error {
	var p MistakeCreatedPayload
	if err := e.DecodePayload(&p); err != nil {
		log.Printf("ocr consumer: 无法解析的 payload（跳过） event=%s: %v", e.ID, err)
		return nil
	}
	mistakeID, err := uuid.Parse(p.MistakeID)
	if err != nil {
		log.Printf("ocr consumer: 非法 mistake_id（跳过） event=%s mistake_id=%q", e.ID, p.MistakeID)
		return nil
	}
	// user_id 解析：载荷缺失（旧版发布方的事件）时只读回填 mistakes 属主兜底；
	// 载荷带但非法 / mistakes 查无此行视为坏消息，记日志跳过（重投无意义）
	userID, err := uuid.Parse(p.UserID)
	if p.UserID == "" {
		err = c.pool.QueryRow(ctx,
			`SELECT user_id FROM mistakes WHERE id = $1`, mistakeID).Scan(&userID)
	}
	if err != nil {
		log.Printf("ocr consumer: 无法确定 user_id（跳过） event=%s mistake_id=%s user_id=%q: %v",
			e.ID, mistakeID, p.UserID, err)
		return nil
	}

	tx, err := c.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)

	// 幂等闸：event_id 已处理则直接成功（processed_events.event_id 为 PK，
	// 强于 event_id+consumer 唯一约束，ON CONFLICT 无需指定列）。
	var processedID string
	err = tx.QueryRow(ctx,
		`INSERT INTO processed_events (event_id, consumer) VALUES ($1, $2)
		 ON CONFLICT DO NOTHING RETURNING event_id::text`,
		e.ID, Name).Scan(&processedID)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil // 重复事件：幂等命中
	}
	if err != nil {
		return err
	}

	if p.ImageURL != "" {
		if _, err := tx.Exec(ctx,
			`INSERT INTO ocr_tasks (mistake_id, user_id, image_url, status) VALUES ($1, $2, $3, 'PENDING')`,
			mistakeID, userID, p.ImageURL); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}
