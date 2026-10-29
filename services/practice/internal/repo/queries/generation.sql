-- ========== 生成任务队列 ==========

-- name: ClaimGenerationTask :one
-- worker 抢任务：多实例并发安全（SKIP LOCKED）；claimed_at 记录认领时刻，
-- 供僵尸回收（worker 宕机/LLM 卡死导致 GENERATING 永不推进，见 RequeueStaleGenerationTasks）。
-- 按 created_at 先进先出：ORDER BY id 是 UUID 随机序，积压时新任务可能被饿死
UPDATE generation_tasks SET status = 'GENERATING', claimed_at = now()
WHERE id = (
    SELECT id FROM generation_tasks
    WHERE status = 'PENDING'
    ORDER BY created_at, id
    FOR UPDATE SKIP LOCKED
    LIMIT 1
)
RETURNING *;

-- name: RequeueStaleGenerationTasks :execrows
-- 僵尸回收：GENERATING 超 $1 分钟的任务回队 PENDING（清 claimed_at 供下次认领刷新）。
-- 由 worker 每个 tick 执行；慢 worker 与回收并发时最坏重复生成一次
-- （CountSetOpenTasks 仍计 PENDING 为未完成，套卷就绪判定不受影响）
UPDATE generation_tasks SET status = 'PENDING', claimed_at = NULL
WHERE status = 'GENERATING' AND claimed_at < now() - make_interval(mins => $1);

-- name: InsertGenerationTask :one
INSERT INTO generation_tasks (user_id, mistake_id, gen_type, count, template_id, template_ver, practice_set_id)
VALUES ($1, $2, $3, $4, $5, $6, $7)
RETURNING *;

-- name: MarkGenerationTaskVerifying :exec
UPDATE generation_tasks SET status = 'VERIFYING', provider = $2
WHERE id = $1;

-- name: MarkGenerationTaskDone :exec
UPDATE generation_tasks SET status = 'DONE', finished_at = now()
WHERE id = $1;

-- name: RetryGenerationTask :exec
-- 交叉验证不一致/解析失败 → 回队重试（retry_count 上限由管线控制，§9.3 ≤ 2 次）
-- claimed_at 一并清除：重排队后由下次认领重新计时（僵尸回收口径统一）
UPDATE generation_tasks SET status = 'PENDING', retry_count = retry_count + 1, error = $2, claimed_at = NULL
WHERE id = $1;

-- name: FailGenerationTask :exec
UPDATE generation_tasks SET status = 'FAILED', error = $2, finished_at = now()
WHERE id = $1;

-- name: CountSetOpenTasks :one
-- 套卷 READY 判定：无未完成任务
SELECT count(*)::bigint FROM generation_tasks
WHERE practice_set_id = $1 AND status IN ('PENDING', 'GENERATING', 'VERIFYING');

-- ========== 模板 ==========

-- name: GetLatestTemplate :one
SELECT * FROM prompt_templates
WHERE id = $1 AND enabled = true
ORDER BY version DESC
LIMIT 1;

-- ========== 生成的题 ==========

-- name: GetLatestSubjectTemplate :one
SELECT * FROM prompt_templates
WHERE id = sqlc.arg('id') AND enabled = true AND gen_type = 'VARIANT'
  AND (subject_id = sqlc.narg('subject_id') OR subject_id IS NULL)
ORDER BY (subject_id IS NULL), version DESC
LIMIT 1;

-- name: InsertGeneratedProblem :one
-- RETURNING 显式列清单（不含 embedding）：NULL embedding 无法扫进 pgvector.Vector，
-- 且调用方（pipeline）不用返回值中的 embedding
INSERT INTO generated_problems (task_id, user_id, mistake_id, content, confidence_score, verify_method, simhash, embedding, subject_id)
VALUES ($1, $2, $3, $4, $5, $6, $7, sqlc.narg('embedding')::vector, sqlc.narg('subject_id'))
RETURNING id, task_id, user_id, mistake_id, content, confidence_score, verify_method, status, simhash, created_at, sync_seq;

-- name: ListSimhashesForMistake :many
-- SimHash 去重（§9.3 第④层前置过滤；语义层见 FindSimilarProblem）
SELECT simhash FROM generated_problems
WHERE mistake_id = $1 AND status = 'ACTIVE' AND simhash IS NOT NULL;

-- name: FindSimilarProblem :one
-- 语义去重（§9.3 第④层增强）：同错题 ACTIVE 且已有 embedding 的题里取余弦最近邻。
-- NULL embedding 的历史行不参与（WHERE embedding IS NOT NULL）；无候选时返回空（调用方按 ErrNoRows 处理）。
SELECT id, (1 - (embedding <=> sqlc.arg('embedding')::vector))::float8 AS similarity
FROM generated_problems
WHERE mistake_id = sqlc.arg('mistake_id') AND status = 'ACTIVE' AND embedding IS NOT NULL
ORDER BY embedding <=> sqlc.arg('embedding')::vector
LIMIT 1;

-- name: ListProblemsForSet :many
-- 套卷就绪时组装题目：取该套卷全部任务产出的有效题
-- 显式列清单（不含 embedding）：NULL embedding 扫不进 pgvector.Vector
SELECT gp.id, gp.task_id, gp.user_id, gp.mistake_id, gp.content,
       gp.confidence_score, gp.verify_method, gp.status, gp.simhash,
       gp.created_at, gp.sync_seq
FROM generated_problems gp
JOIN generation_tasks gt ON gt.id = gp.task_id
WHERE gt.practice_set_id = $1 AND gp.status = 'ACTIVE'
ORDER BY gp.created_at, gp.id;

-- name: FlagProblem :exec
-- 用户反馈「题目有误」→ 进入审核队列
UPDATE generated_problems SET status = 'FLAGGED'
WHERE id = $1 AND user_id = $2;

-- name: ListStuckGeneratingSets :many
-- 超时兜底：GENERATING 超 N 分钟且无未完成任务（任务全 FAILED 或 worker 宕机漏判）
SELECT s.id FROM practice_sets s
WHERE s.status = 'GENERATING'
  AND s.created_at < now() - make_interval(mins => $2)
  AND NOT EXISTS (SELECT 1 FROM generation_tasks t
                  WHERE t.practice_set_id = s.id
                    AND t.status IN ('PENDING', 'GENERATING', 'VERIFYING'))
ORDER BY s.created_at
LIMIT $1;

-- name: FailPracticeSet :exec
-- 生成全失败的终态（客户端可提示重试）
UPDATE practice_sets SET status = 'FAILED' WHERE id = $1 AND status = 'GENERATING';
