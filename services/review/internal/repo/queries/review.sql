-- name: CreatePlan :one
-- 错题确认后创建复习计划；初始间隔 1 天（reviewengine.Initial）
-- 幂等：同一错题重复确认不产生第二个计划
INSERT INTO review_plans (user_id, mistake_id, next_review_at)
VALUES ($1, $2, $3)
ON CONFLICT (user_id, mistake_id) DO NOTHING
RETURNING *;

-- name: GetPlanByMistake :one
SELECT * FROM review_plans
WHERE user_id = $1 AND mistake_id = $2;

-- name: GetPlanForUpdate :one
-- 复习提交/判分回灌时行锁，防并发写
SELECT * FROM review_plans
WHERE id = $1 AND user_id = $2
FOR UPDATE;

-- name: GetPlanByMistakeForUpdate :one
-- 判分回灌按错题定位计划并加行锁（锁顺序与 SubmitReviewLog 一致：先 plan 后 mistake，防死锁环）
SELECT * FROM review_plans
WHERE user_id = $1 AND mistake_id = $2
FOR UPDATE;

-- name: UpdatePlanAfterReview :one
UPDATE review_plans
SET interval_days = $3, ease_factor = $4, review_count = $5,
    lapse_count = $6, consecutive_remembered = $7, next_review_at = $8
WHERE id = $1 AND user_id = $2
RETURNING *;

-- name: GetMistakeMasteryForUpdate :one
-- 掌握度迁移判断：与计划更新同事务锁 mistakes 行（复习引擎维护 mistakes.mastery，见 mistakes.sql 注释）
SELECT mastery FROM mistakes
WHERE id = $1 AND user_id = $2
FOR UPDATE;

-- name: GetMistakeMastery :one
-- 单点读取：ReviewPlan.mastery 冗余字段回包填充（权威值在 mistakes.mastery）
SELECT mastery FROM mistakes
WHERE id = $1 AND user_id = $2;

-- name: GetMistakeMasteries :many
-- 批量读取（GetTodayQueue/SyncPull 列表场景，避免 N+1）
SELECT id, mastery FROM mistakes
WHERE user_id = $1 AND id = ANY($2::uuid[]);

-- name: UpdateMistakeMastery :exec
-- 复习引擎回写掌握度；mastery 实际变化时才刷新 mastery_changed_at（stats 精确 mastered 口径）
UPDATE mistakes
SET mastery = sqlc.arg(mastery)::mastery_status,
    mastery_changed_at = CASE WHEN mastery IS DISTINCT FROM sqlc.arg(mastery)::mastery_status
                              THEN now()
                              ELSE mastery_changed_at
                         END
WHERE id = $1 AND user_id = $2;

-- name: GetTodayQueue :many
-- 今日到期队列（SYNC 之外的服务端视图；离线时客户端本地同算法生成）
-- join mistakes 过滤已软删/已归档错题的计划：删除或归档后不再出现在今日队列
-- （计划行保留，复习历史与同步口径不受影响；取消归档后按原 next_review_at 重新到期）
SELECT rp.* FROM review_plans rp
JOIN mistakes m ON m.id = rp.mistake_id AND m.deleted_at IS NULL AND m.archived_at IS NULL
WHERE rp.user_id = $1 AND rp.next_review_at <= now()
ORDER BY rp.next_review_at
LIMIT $2;

-- name: InsertReviewLog :one
-- append-only + 幂等（客户端 UUID 主键）
INSERT INTO review_logs (id, plan_id, user_id, mistake_id, grade, duration_ms, reviewed_at)
VALUES ($1, $2, $3, $4, $5, $6, $7)
ON CONFLICT (id) DO NOTHING
RETURNING *;

-- name: PullPlanChanges :many
-- 同步下行（SYNC_PROTOCOL.md §5.2 同构：窗口内去重 + 升序）
SELECT * FROM (
    SELECT DISTINCT ON (id) *
    FROM review_plans
    WHERE user_id = $1 AND sync_seq > $2
    ORDER BY id, sync_seq DESC
) t
ORDER BY sync_seq
LIMIT $3;

-- name: PullLogChanges :many
SELECT * FROM (
    SELECT DISTINCT ON (id) *
    FROM review_logs
    WHERE user_id = $1 AND sync_seq > $2
    ORDER BY id, sync_seq DESC
) t
ORDER BY sync_seq
LIMIT $3;

-- name: MinReviewSyncSeq :one
-- 游标过期检测：plans 与 logs 共用 review_sync_seq
SELECT coalesce(min(s), 0)::bigint AS min_seq FROM (
    SELECT min(rp.sync_seq) AS s FROM review_plans rp WHERE rp.user_id = $1
    UNION ALL
    SELECT min(rl.sync_seq) AS s FROM review_logs rl WHERE rl.user_id = $1
) t;

-- name: GetProcessedEvent :one
-- ApplyPracticeResult 幂等（attempt_id 作 event_id）
SELECT event_id FROM processed_events
WHERE event_id = $1 AND consumer = 'review-svc';

-- name: InsertProcessedEvent :one
-- 冲突返回 ErrNoRows：调用方据此判定幂等命中并回滚跳过（并发双通道只生效一次）
INSERT INTO processed_events (event_id, consumer)
VALUES ($1, 'review-svc')
ON CONFLICT (event_id) DO NOTHING
RETURNING event_id;

-- name: GetProcessedMutation :one
SELECT mutation_id, result FROM processed_mutations
WHERE mutation_id = $1;

-- name: InsertProcessedMutation :exec
INSERT INTO processed_mutations (mutation_id, user_id, result)
VALUES ($1, $2, $3)
ON CONFLICT (mutation_id) DO NOTHING;

-- name: CountPlansCreatedToday :one
-- 今日新增配额口径：今天创建的复习计划数（新错题进入复习）
SELECT count(*)::bigint FROM review_plans
WHERE user_id = $1 AND created_at >= CURRENT_DATE;
