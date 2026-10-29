// Package worker 生成任务消费循环：认领任务 → 管线处理 → 套卷就绪判定。
package worker

import (
	"context"
	"errors"
	"log"
	"time"

	"github.com/google/uuid"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/services/practice/internal/pipeline"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

type Worker struct {
	pool     *pgxpool.Pool
	pipeline *pipeline.Pipeline
	interval time.Duration
	consumer eventbus.Consumer // nil = 纯轮询（未配置 Kafka 的部署）
}

func New(pool *pgxpool.Pool, p *pipeline.Pipeline) *Worker {
	return &Worker{pool: pool, pipeline: p, interval: 30 * time.Second}
}

// WithConsumer 注入事件消费者（main 经 eventbus.NewConsumerFromEnv 构造；注入后走事件驱动）。
func (w *Worker) WithConsumer(c eventbus.Consumer) *Worker {
	w.consumer = c
	return w
}

// Run 阻塞运行消费循环。事件驱动为实时路径：generation.requested 到达即跑一次 tick
// （事件幂等无害——SKIP LOCKED 认领与条件回写已保证重复 tick 安全）；
// 30s 轮询降级为兜底（事件丢失/worker 重启间隙的积压任务）。
func (w *Worker) Run(ctx context.Context) {
	if w.consumer != nil {
		go func() {
			err := w.consumer.Subscribe(ctx, eventbus.TopicGenerationRequested,
				func(hctx context.Context, _ eventbus.Event) error {
					w.tick(hctx)
					return nil // 触发信号无需重投：tick 失败由兜底轮询补上
				})
			if err != nil && ctx.Err() == nil {
				log.Printf("subscribe %s: %v", eventbus.TopicGenerationRequested, err)
			}
		}()
	}
	ticker := time.NewTicker(w.interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			w.tick(ctx)
		}
	}
}

// stuckSetTimeoutMin 套卷生成超时（分钟）：超时且无未完成任务 → 有题组装 / 无题 FAILED
const stuckSetTimeoutMin = 15

// zombieTaskTimeoutMin 任务认领超时（分钟）：GENERATING 超时视为僵尸
// （worker 宕机/LLM 卡死），回队 PENDING 由其他实例重认领
const zombieTaskTimeoutMin = 10

func (w *Worker) tick(ctx context.Context) {
	w.sweepStuckSets(ctx)

	q := sqlcdb.New(w.pool)
	// 僵尸任务回收先于认领：本 tick 即可抢到回队任务，不必等下一轮
	if n, err := q.RequeueStaleGenerationTasks(ctx, zombieTaskTimeoutMin); err != nil {
		log.Printf("requeue stale generation tasks: %v", err)
	} else if n > 0 {
		log.Printf("回收 %d 个僵尸生成任务（GENERATING 超 %d 分钟）", n, zombieTaskTimeoutMin)
	}

	task, err := q.ClaimGenerationTask(ctx)
	if errors.Is(err, pgx.ErrNoRows) {
		return
	}
	if err != nil {
		log.Printf("claim task: %v", err)
		return
	}

	if err := w.pipeline.ProcessTask(ctx, task); err != nil {
		log.Printf("process task %s: %v", task.ID, err)
		return
	}

	// 套卷就绪判定：该套卷无未完成任务 → 组装题目 → READY
	if !task.PracticeSetID.Valid {
		return
	}
	w.finalizeSetIfDrained(ctx, task.PracticeSetID.Bytes)
}

// finalizeSetIfDrained 套卷无未完成任务时收尾：有有效题 → 组装 READY；无题 → FAILED。
func (w *Worker) finalizeSetIfDrained(ctx context.Context, setID uuid.UUID) {
	q := sqlcdb.New(w.pool)
	open, err := q.CountSetOpenTasks(ctx, pgtype.UUID{Bytes: setID, Valid: true})
	if err != nil {
		log.Printf("count open tasks: %v", err)
		return
	}
	if open > 0 {
		return
	}
	problems, err := q.ListProblemsForSet(ctx, pgtype.UUID{Bytes: setID, Valid: true})
	if err != nil {
		log.Printf("list set problems: %v", err)
		return
	}
	if len(problems) == 0 {
		// 任务全失败：置 FAILED 终态（原行为：永远卡 GENERATING）
		if err := q.FailPracticeSet(ctx, setID); err != nil {
			log.Printf("fail set %s: %v", setID, err)
			return
		}
		log.Printf("practice set %s FAILED（生成任务全部失败）", setID)
		return
	}
	if err := w.assembleSet(ctx, pgtype.UUID{Bytes: setID, Valid: true}); err != nil {
		log.Printf("assemble set %s: %v", setID, err)
		return
	}
	log.Printf("practice set %s ready", setID)
}

// sweepStuckSets 超时兜底：worker 宕机或 finalize 漏判时，GENERATING 超时套卷照样收尾。
// 循环直到无积压：脏库/长期宕机下卡卷可能超过单批上限，一次 tick 排空；
// maxSweepPerTick 防 finalize 持续失败（状态不变）时的死循环，剩余下个 tick 继续。
func (w *Worker) sweepStuckSets(ctx context.Context) {
	q := sqlcdb.New(w.pool)
	processed := 0
	for processed < maxSweepPerTick {
		ids, err := q.ListStuckGeneratingSets(ctx, sqlcdb.ListStuckGeneratingSetsParams{
			Limit: 10, Mins: stuckSetTimeoutMin,
		})
		if err != nil {
			log.Printf("list stuck sets: %v", err)
			return
		}
		if len(ids) == 0 {
			return
		}
		for _, id := range ids {
			w.finalizeSetIfDrained(ctx, id)
		}
		processed += len(ids)
	}
	log.Printf("sweepStuckSets 达单轮上限 %d，剩余卡卷下个 tick 继续", maxSweepPerTick)
}

// maxSweepPerTick 单轮清扫上限（防 finalize 异常导致状态不变时的死循环）
const maxSweepPerTick = 200

// generationCompletedPayload generation.completed 事件载荷（§5.2）：
// notification-svc 消费推送「练习卷已备好」。
type generationCompletedPayload struct {
	UserID     uuid.UUID `json:"user_id"`
	SetID      uuid.UUID `json:"set_id"`
	TotalCount int32     `json:"total_count"`
}

// assembleSet 把套卷下全部有效生成题组装为 practice_items 并置 READY，
// 同事务落 generation.completed outbox 事件（§5.3：状态变更必发事件）。
func (w *Worker) assembleSet(ctx context.Context, setID pgtype.UUID) error {
	tx, err := w.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)

	problems, err := q.ListProblemsForSet(ctx, setID)
	if err != nil {
		return err
	}
	if len(problems) == 0 {
		return nil // 防御：调用方（finalizeSetIfDrained）已判空题置 FAILED，此分支不应到达
	}
	for i, p := range problems {
		if err := q.InsertPracticeItem(ctx, sqlcdb.InsertPracticeItemParams{
			SetID: setID.Bytes, ProblemID: p.ID, MistakeID: p.MistakeID, Seq: int16(i + 1),
		}); err != nil {
			return err
		}
	}
	if err := q.SetPracticeSetReady(ctx, setID.Bytes); err != nil {
		return err
	}

	// 载荷字段取自 practice_sets（user_id 作事件 key 保证同用户分区有序）
	var userID uuid.UUID
	var totalCount int16
	if err := tx.QueryRow(ctx,
		`SELECT user_id, total_count FROM practice_sets WHERE id = $1`, setID.Bytes,
	).Scan(&userID, &totalCount); err != nil {
		return err
	}
	e, err := eventbus.NewEvent(eventbus.TopicGenerationCompleted, generationCompletedPayload{
		UserID: userID, SetID: setID.Bytes, TotalCount: int32(totalCount),
	})
	if err != nil {
		return err
	}
	if err := (outbox.Publisher{}).PublishTx(ctx, tx, eventbus.TopicGenerationCompleted, userID.String(), e); err != nil {
		return err
	}
	return tx.Commit(ctx)
}
