-- name: GetMistakeUserID :one
-- 事件消费路径无用户上下文：按 mistake_id 反查属主（mistake.recognized 消费）
-- 过滤 deleted_at：已软删错题视为不存在，消费方直接视为消费完成
SELECT user_id FROM mistakes WHERE id = $1 AND deleted_at IS NULL;

-- name: GetProcessedEvent :one
-- mistake.recognized 消费幂等（event_id 去重，ARCHITECTURE.md §5.3）
SELECT event_id FROM processed_events
WHERE event_id = $1 AND consumer = 'mistake-svc';

-- name: InsertProcessedEvent :exec
INSERT INTO processed_events (event_id, consumer)
VALUES ($1, 'mistake-svc')
ON CONFLICT (event_id) DO NOTHING;
