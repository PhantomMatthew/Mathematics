// Package outbox 事件可靠性：业务写库与事件落 outbox_events 同事务（§5.3），
// relay 进程异步投递到 Kafka。私有化无 Kafka 时事件滞留表内，恢复后自动补投。
package outbox

import (
	"context"
	"fmt"
	"log"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
)

// Publisher 业务侧事件发布器。PublishTx 必须与业务写库共用事务。
type Publisher struct{}

func NewPublisher() *Publisher { return &Publisher{} }

// PublishTx 在调用方事务内写 outbox（原子性保证的来源）。
// key 随事件持久化（message_key 列），relay 投递时原样恢复——
// key 通常是 user_id，是 Kafka Hash 分区保证同用户事件有序的依据（§5.2）。
func (Publisher) PublishTx(ctx context.Context, tx pgx.Tx, topic, key string, e eventbus.Event) error {
	_, err := tx.Exec(ctx,
		`INSERT INTO outbox_events (event_id, event_type, message_key, payload, trace_id) VALUES ($1, $2, $3, $4, $5)
		 ON CONFLICT (event_id) DO NOTHING`,
		e.ID, topic, nullIfEmpty(key), e.Payload, nullIfEmpty(e.TraceID))
	if err != nil {
		return fmt.Errorf("outbox insert: %w", err)
	}
	return nil
}

// Publish 独立事务写 outbox（无业务写库场景，如纯事件触发）。
func (Publisher) Publish(ctx context.Context, pool *pgxpool.Pool, topic, key string, e eventbus.Event) error {
	tx, err := pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err := (Publisher{}).PublishTx(ctx, tx, topic, key, e); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func nullIfEmpty(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}

// Relay 默认值。maxAttempts：单事件投递失败次数上限，超限置 dead_at 死信，
// 防一条永久性失败事件（毒消息）卡死整批（队头阻塞）。
const (
	defaultMaxAttempts    = 25
	defaultPublishTimeout = 30 * time.Second
)

// Relay outbox → Kafka 投递进程。多实例安全（SKIP LOCKED）。
type Relay struct {
	pool      *pgxpool.Pool
	publisher eventbus.Publisher
	interval  time.Duration
	batchSize int
	// 测试可注入小值；零值由 NewRelay 覆盖为默认
	maxAttempts    int
	publishTimeout time.Duration // 事务内同步外呼的单次投递超时
}

func NewRelay(pool *pgxpool.Pool, publisher eventbus.Publisher) *Relay {
	return &Relay{
		pool:           pool,
		publisher:      publisher,
		interval:       500 * time.Millisecond,
		batchSize:      100,
		maxAttempts:    defaultMaxAttempts,
		publishTimeout: defaultPublishTimeout,
	}
}

// Run 阻塞运行，ctx 取消时退出。
func (r *Relay) Run(ctx context.Context) {
	ticker := time.NewTicker(r.interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if n, err := r.flushOnce(ctx); err != nil {
				log.Printf("outbox relay: %v", err)
			} else if n > 0 {
				log.Printf("outbox relay: 投递 %d 条", n)
			}
		}
	}
}

// flushOnce 投递一批，返回投递数（导出供测试）。
func (r *Relay) flushOnce(ctx context.Context) (int, error) {
	tx, err := r.pool.Begin(ctx)
	if err != nil {
		return 0, err
	}
	defer tx.Rollback(ctx)

	rows, err := tx.Query(ctx,
		`SELECT event_id, event_type, message_key, payload, trace_id, occurred_at, attempt_count FROM outbox_events
		 WHERE published_at IS NULL AND dead_at IS NULL
		 ORDER BY occurred_at
		 LIMIT $1
		 FOR UPDATE SKIP LOCKED`, r.batchSize)
	if err != nil {
		return 0, err
	}
	type pending struct {
		id, topic string
		key       *string
		payload   []byte
		traceID   *string
		at        time.Time
		attempts  int
	}
	var batch []pending
	for rows.Next() {
		var p pending
		if err := rows.Scan(&p.id, &p.topic, &p.key, &p.payload, &p.traceID, &p.at, &p.attempts); err != nil {
			rows.Close()
			return 0, err
		}
		batch = append(batch, p)
	}
	rows.Close()

	delivered := 0
	for _, p := range batch {
		e := eventbus.Event{ID: p.id, Type: p.topic, OccurredAt: p.at, Payload: p.payload}
		if p.traceID != nil {
			e.TraceID = *p.traceID
		}
		// key 原样恢复（user_id → Hash 分区保同用户事件有序，§5.2）；历史无 key 行按空 key 均衡
		var key string
		if p.key != nil {
			key = *p.key
		}
		// 事务内同步外呼必须带超时，防 Kafka 不可达时行锁长期占用拖垮整表投递
		pubCtx, cancel := context.WithTimeout(ctx, r.publishTimeout)
		err := r.publisher.Publish(pubCtx, p.topic, key, e)
		cancel()
		if err != nil {
			// 不再整批中断：失败事件 attempt_count++，超上限置 dead_at 死信，
			// 批内后续事件照常投递——毒消息只自身出局，不饿死身后队列
			if p.attempts+1 >= r.maxAttempts {
				log.Printf("outbox 死信: event %s (topic %s) 连续 %d 次投递失败，置 dead_at: %v",
					p.id, p.topic, p.attempts+1, err)
				if _, uerr := tx.Exec(ctx,
					`UPDATE outbox_events SET attempt_count = attempt_count + 1, dead_at = now() WHERE event_id = $1`, p.id); uerr != nil {
					return delivered, uerr
				}
			} else {
				log.Printf("outbox relay: 投递失败（第 %d 次，上限 %d）event %s: %v",
					p.attempts+1, r.maxAttempts, p.id, err)
				if _, uerr := tx.Exec(ctx,
					`UPDATE outbox_events SET attempt_count = attempt_count + 1 WHERE event_id = $1`, p.id); uerr != nil {
					return delivered, uerr
				}
			}
			continue
		}
		if _, err := tx.Exec(ctx,
			`UPDATE outbox_events SET published_at = now() WHERE event_id = $1`, p.id); err != nil {
			return delivered, err
		}
		delivered++
	}
	// 末尾统一 commit：成功标记与失败计数同批落库；崩溃则整批回滚下轮重投（at-least-once）
	return delivered, tx.Commit(ctx)
}
