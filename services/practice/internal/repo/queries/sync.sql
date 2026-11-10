-- ========== 同步（scope=practice_data，SYNC_PROTOCOL.md v1.0） ==========

-- name: GetProcessedMutation :one
-- push 幂等（§4.3）
SELECT mutation_id, result FROM processed_mutations
WHERE mutation_id = $1;

-- name: InsertProcessedMutation :exec
INSERT INTO processed_mutations (mutation_id, user_id, result)
VALUES ($1, $2, $3)
ON CONFLICT (mutation_id) DO NOTHING;

-- name: InsertAttemptFromSync :one
-- 同步上行作答（append-only）：主键用 mutation_id（客户端 UUID），重复投递不产生第二条
INSERT INTO practice_attempts (id, item_id, problem_id, user_id, user_answer, duration_ms, attempted_at)
VALUES ($1, $2, $3, $4, $5, $6, $7)
ON CONFLICT (id) DO NOTHING
RETURNING *;

-- 下行主查询（§5.2）：窗口内同一实体只下发最新一次（DISTINCT ON），按 sync_seq 升序

-- name: PullProblemChanges :many
-- 显式列：剥离 embedding（向量不走同步通道，且 NULL 不可扫描）
SELECT id, task_id, user_id, mistake_id, content, confidence_score,
       verify_method, status, simhash, created_at, sync_seq FROM (
    SELECT DISTINCT ON (id) id, task_id, user_id, mistake_id, content,
           confidence_score, verify_method, status, simhash, created_at, sync_seq
    FROM generated_problems
    WHERE user_id = $1 AND sync_seq > $2
    ORDER BY id, sync_seq DESC
) t
ORDER BY sync_seq
LIMIT $3;

-- name: PullSetChanges :many
SELECT * FROM (
    SELECT DISTINCT ON (id) *
    FROM practice_sets
    WHERE user_id = $1 AND sync_seq > $2
    ORDER BY id, sync_seq DESC
) t
ORDER BY sync_seq
LIMIT $3;

-- name: PullItemChanges :many
-- practice_items 无 user_id，经 set 归属过滤
SELECT t.*, (t.set_source = 'BANK') AS is_bank FROM (
    SELECT DISTINCT ON (i.id) i.*, s.source AS set_source
    FROM practice_items i
    JOIN practice_sets s ON s.id = i.set_id
    WHERE s.user_id = $1 AND i.sync_seq > $2
    ORDER BY i.id, i.sync_seq DESC
) t
ORDER BY sync_seq
LIMIT $3;

-- name: PullAttemptChanges :many
SELECT t.id, t.item_id, t.problem_id, t.user_id, t.user_answer, t.is_correct, t.graded_by,
       t.duration_ms, t.reported, t.attempted_at, t.sync_seq, t.score_ratio,
       t.grade_retry_count, t.grade_last_error, t.mastery_backfill_at, t.provisional,
       (t.set_source = 'BANK') AS is_bank
FROM (
    SELECT DISTINCT ON (a.id) a.*, s.source AS set_source
    FROM practice_attempts a
    JOIN practice_items i ON i.id = a.item_id
    JOIN practice_sets s ON s.id = i.set_id
    WHERE a.user_id = $1 AND a.sync_seq > $2
    ORDER BY a.id, a.sync_seq DESC
) t
ORDER BY t.sync_seq
LIMIT $3;

-- name: MinPracticeSyncSeq :one
-- 游标过期检测（§8.2 CURSOR_EXPIRED）：四表共用 practice_sync_seq 序列
SELECT coalesce(min(s), 0)::bigint AS min_seq FROM (
    SELECT min(gp.sync_seq) AS s FROM generated_problems gp WHERE gp.user_id = $1
    UNION ALL
    SELECT min(ps2.sync_seq) FROM practice_sets ps2 WHERE ps2.user_id = $1
    UNION ALL
    SELECT min(i.sync_seq) FROM practice_items i
    JOIN practice_sets ps ON ps.id = i.set_id WHERE ps.user_id = $1
    UNION ALL
    SELECT min(pa.sync_seq) FROM practice_attempts pa WHERE pa.user_id = $1
) t;
