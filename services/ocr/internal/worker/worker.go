// Package worker OCR 任务消费循环：认领任务 → 调供应商识别 → llm-gateway 知识点打标
// → 回写 mistake-svc → 收尾。
//
// 人工复核 runbook（死信任务）：
// OCR 任务重试耗尽（retry_count >= 3 后再失败）置 FAILED，日志打「OCR 死信」关键字，
// 运维按该关键字配置告警。处理流程：
//
//  1. 查死信任务：
//     SELECT id, mistake_id, user_id, image_url, retry_count, processed_at
//     FROM ocr_tasks WHERE status = 'FAILED' ORDER BY id;
//  2. 人工核对图片可达性 / 供应商配额后，重置回 PENDING 等待 worker 重新认领：
//     UPDATE ocr_tasks SET status = 'PENDING', retry_count = 0, processed_at = NULL,
//     next_retry_at = NULL WHERE id = <任务ID> AND status = 'FAILED';
//  3. 确认图片已失效（如对象存储已删）则不回队，线下补录错题内容后保持 FAILED 归档。
package worker

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/services/ocr/internal/clients"
	"github.com/phantommatthew/mathematics/services/ocr/internal/provider"
	"github.com/phantommatthew/mathematics/services/ocr/internal/repo/sqlcdb"
)

// recognizedPayload mistake.recognized 事件载荷（§5.2：mistake-svc / notification-svc 消费）。
// user_id 必填：notification-svc 按它确定推送目标（来自 ocr_tasks.user_id 冗余列，000009）。
type recognizedPayload struct {
	MistakeID      string          `json:"mistake_id"`
	UserID         string          `json:"user_id"`
	Recognized     json.RawMessage `json:"recognized"`
	SuggestedKpIDs []int64         `json:"suggested_kp_ids"`
}

// ResultWriter mistake-svc 回写接口（*clients.OcrResultWriter 实现；测试可注入 fake）。
type ResultWriter interface {
	Apply(ctx context.Context, userID uuid.UUID, mistakeID string, r *mistakev1.ApplyOcrResultRequest) error
}

// KpTagger 知识点打标接口（*clients.LLMClient 实现，走 llm-gateway TAG_KP；测试可注入 fake）。
type KpTagger interface {
	TagKp(ctx context.Context, userID, mistakeID uuid.UUID, stemText string) ([]int64, error)
}

type Worker struct {
	pool     *pgxpool.Pool
	provider provider.OcrProvider
	writer   ResultWriter
	tagger   KpTagger
	pub      outbox.Publisher
	interval time.Duration
}

// New tagger 可为 nil：跳过打标，suggested_kp_ids 沿用 provider 返回值。
func New(pool *pgxpool.Pool, p provider.OcrProvider, w ResultWriter, tagger KpTagger) *Worker {
	return &Worker{pool: pool, provider: p, writer: w, tagger: tagger, pub: *outbox.NewPublisher(), interval: 2 * time.Second}
}

// Run 阻塞运行消费循环。任务由 consumer（mistake.created 事件）生成，本循环只做执行与重试。
func (w *Worker) Run(ctx context.Context) {
	ticker := time.NewTicker(w.interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			w.Tick(ctx)
		}
	}
}

// Tick 处理一个任务：认领 → 识别 → 回写 → DONE；失败回队 PENDING（retry_count<3，
// 按指数退避设 next_retry_at：30s/2m/8m）否则 FAILED；熔断拒绝（ErrCircuitOpen）
// 延迟回队但不计重试。
func (w *Worker) Tick(ctx context.Context) {
	q := sqlcdb.New(w.pool)
	if err := q.RecoverOcrTasks(ctx); err != nil {
		log.Printf("recover ocr tasks: %v", err)
		return
	}
	task, err := q.ClaimOcrTask(ctx)
	if errors.Is(err, pgx.ErrNoRows) {
		return
	}
	if err != nil {
		log.Printf("claim ocr task: %v", err)
		return
	}
	ctx, cancel := context.WithTimeout(ctx, 9*time.Minute)
	defer cancel()

	res, err := w.provider.Recognize(ctx, task.ImageUrl)
	if err != nil {
		// ErrCircuitOpen 单独处理：延迟回队但不增 retry_count——熔断冷却是
		// 供应商侧状态，不应烧任务的重试预算（否则熔断期任务会被误判死信）
		if errors.Is(err, provider.ErrCircuitOpen) {
			log.Printf("recognize task %d: %v（熔断冷却 %s 后回队，不计重试）", task.ID, err, circuitCooldownDelay)
			w.cooldown(ctx, q, task)
			return
		}
		log.Printf("recognize task %d: %v", task.ID, err)
		w.fail(ctx, q, task)
		return
	}

	// 知识点打标（llm-gateway TAG_KP）：识别成功后、回写前调用。
	// 打标失败降级为空列表，不阻断 OCR 主流程（suggested_kp_ids 仅作推荐，确认页可人工补标）。
	if w.tagger != nil {
		kpIDs, err := w.tagger.TagKp(ctx, task.UserID, task.MistakeID, res.Text)
		if err != nil {
			log.Printf("tag kp task %d (mistake %s): %v（降级为空列表）", task.ID, task.MistakeID, err)
			kpIDs = nil
		}
		res.SuggestedKpIDs = kpIDs
	}

	// 回写 mistake-svc（x-user-id 由 writer 注入；user_id 来自 ocr_tasks.user_id 冗余列）。
	// ApplyOcrResult RPC 保留为补偿通道（§5.2）：outbox 事件因 Kafka 未配置或 relay 投递失败
	// 无法到达 mistake-svc 时，由该直连调用保证结果同步回写；事件正常投递时消费侧按
	// event_id 幂等去重，双通道不会重复生效。
	req := &mistakev1.ApplyOcrResultRequest{
		Recognized:     clients.RecognizedContent(task.ImageUrl, res.Text, res.Latex),
		SuggestedKpIds: res.SuggestedKpIDs,
		ResultId:       uuid.NewSHA1(uuid.NameSpaceOID, []byte(fmt.Sprintf("ocr:%d", task.ID))).String(),
	}
	if err := w.writer.Apply(ctx, task.UserID, task.MistakeID.String(), req); err != nil {
		log.Printf("apply ocr result task %d (mistake %s): %v", task.ID, task.MistakeID, err)
		w.fail(ctx, q, task)
		return
	}

	raw, err := json.Marshal(struct {
		provider.Result
		Provider string `json:"provider"`
	}{*res, w.provider.Name()})
	if err != nil {
		log.Printf("marshal result task %d: %v", task.ID, err)
		w.fail(ctx, q, task)
		return
	}

	// 权威路径：同事务落识别结果 + outbox 事件 mistake.recognized（§5.3 原子性来源）。
	var payload recognizedPayload
	payload.MistakeID = task.MistakeID.String()
	payload.UserID = task.UserID.String()
	payload.Recognized, err = json.Marshal(req.Recognized)
	if err != nil {
		w.fail(ctx, q, task)
		return
	}
	payload.SuggestedKpIDs = res.SuggestedKpIDs
	ev, err := eventbus.NewEvent(eventbus.TopicMistakeRecognized, payload)
	if err != nil {
		log.Printf("build event task %d: %v", task.ID, err)
		w.fail(ctx, q, task)
		return
	}
	ev.ID = req.ResultId
	tx, err := w.pool.Begin(ctx)
	if err != nil {
		log.Printf("begin tx task %d: %v", task.ID, err)
		w.fail(ctx, q, task)
		return
	}
	defer tx.Rollback(ctx)
	n, err := sqlcdb.New(tx).MarkOcrTaskDone(ctx, sqlcdb.MarkOcrTaskDoneParams{ID: task.ID, Result: raw, ClaimToken: task.ClaimToken})
	if err != nil {
		log.Printf("mark done task %d: %v", task.ID, err)
		return
	}
	if n == 0 {
		return
	}
	if err := w.pub.PublishTx(ctx, tx, eventbus.TopicMistakeRecognized, task.UserID.String(), ev); err != nil {
		log.Printf("outbox event task %d: %v", task.ID, err)
		return
	}
	if err := tx.Commit(ctx); err != nil {
		log.Printf("commit task %d: %v", task.ID, err)
	}
}

// circuitCooldownDelay 熔断拒绝（ErrCircuitOpen）后的回队延迟，与 Breaker 默认冷却期对齐。
const circuitCooldownDelay = 30 * time.Second

// cooldown 熔断冷却回队：设 next_retry_at 延迟认领，不增 retry_count。
func (w *Worker) cooldown(ctx context.Context, q *sqlcdb.Queries, task sqlcdb.OcrTask) {
	err := q.RequeueOcrTaskAfterCooldown(ctx, sqlcdb.RequeueOcrTaskAfterCooldownParams{
		ID:          task.ID,
		NextRetryAt: pgtype.Timestamptz{Time: time.Now().Add(circuitCooldownDelay), Valid: true},
		ClaimToken:  task.ClaimToken,
	})
	if err != nil {
		log.Printf("cooldown requeue task %d: %v", task.ID, err)
	}
}

func (w *Worker) fail(ctx context.Context, q *sqlcdb.Queries, task sqlcdb.OcrTask) {
	row, err := q.FailOrRequeueOcrTask(ctx, sqlcdb.FailOrRequeueOcrTaskParams{ID: task.ID, ClaimToken: task.ClaimToken})
	if errors.Is(err, pgx.ErrNoRows) {
		return
	}
	if err != nil {
		log.Printf("requeue/fail task %d: %v", task.ID, err)
		return
	}
	if row.Status == "FAILED" {
		// 死信告警：关键字「OCR 死信」供运维检索/告警，处理流程见包注释 runbook
		log.Printf("OCR 死信: task=%d mistake=%s retry_count=%d 重试耗尽置 FAILED",
			task.ID, row.MistakeID, row.RetryCount)
	}
}
