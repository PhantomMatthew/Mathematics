-- ========== OCR 任务队列（ocr_tasks，db/migrations/000001 + 000009） ==========

-- name: ClaimOcrTask :one
-- worker 抢任务：多实例并发安全（SKIP LOCKED）
-- user_id 为冗余列（000009）：mistake.created 事件消费时写入，不再跨服务子查询 mistakes
-- next_retry_at（000017）：失败退避/熔断冷却期间不可认领，NULL = 立即可认领
UPDATE ocr_tasks SET status = 'PROCESSING', claim_token = gen_random_uuid(), claimed_at = now()
WHERE id = (
    SELECT id FROM ocr_tasks
    WHERE status = 'PENDING'
      AND (next_retry_at IS NULL OR next_retry_at <= now())
    ORDER BY id
    FOR UPDATE SKIP LOCKED
    LIMIT 1
)
RETURNING ocr_tasks.*;

-- name: RecoverOcrTasks :exec
UPDATE ocr_tasks
SET status = CASE WHEN retry_count >= 3 THEN 'FAILED' ELSE 'PENDING' END,
    retry_count = retry_count + 1, claim_token = NULL, claimed_at = NULL,
    processed_at = CASE WHEN retry_count >= 3 THEN now() ELSE NULL END
WHERE status = 'PROCESSING' AND (claimed_at IS NULL OR claimed_at < now() - interval '10 minutes');

-- name: MarkOcrTaskDone :execrows
-- 识别成功且已回写 mistake-svc：落识别结果并收尾
UPDATE ocr_tasks
SET status = 'DONE', result = $2, processed_at = now()
WHERE id = $1 AND claim_token = $3 AND status = 'PROCESSING';

-- name: FailOrRequeueOcrTask :one
-- 失败处理：retry_count < 3 回队 PENDING 等待重试，否则置 FAILED 死信
-- 回队时按指数退避设 next_retry_at（000017）：retry_count（旧值）0/1/2 → 30s/2m/8m
-- RETURNING 带 mistake_id/retry_count：worker 记「OCR 死信」告警日志用
UPDATE ocr_tasks
SET status = CASE WHEN retry_count < 3 THEN 'PENDING' ELSE 'FAILED' END,
    retry_count = retry_count + 1,
    next_retry_at = CASE WHEN retry_count < 3
        THEN now() + interval '30 seconds' * power(4, retry_count)
        ELSE NULL END,
    processed_at = CASE WHEN retry_count < 3 THEN NULL ELSE now() END
WHERE id = $1 AND claim_token = $2 AND status = 'PROCESSING'
RETURNING status, mistake_id, retry_count;

-- name: RequeueOcrTaskAfterCooldown :exec
-- 熔断冷却回队（worker 遇 provider.ErrCircuitOpen）：延迟到 next_retry_at 才可认领，
-- 不增 retry_count——熔断冷却是供应商侧状态，不烧任务的重试预算
UPDATE ocr_tasks
SET status = 'PENDING', next_retry_at = $2
WHERE id = $1 AND claim_token = $3 AND status = 'PROCESSING';
