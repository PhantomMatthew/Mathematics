-- ========== 套卷 ==========

-- name: InsertPracticeSet :one
INSERT INTO practice_sets (user_id, title, source, subject_id, total_count, time_limit_s)
VALUES ($1, $2, $3, $4, $5, $6)
RETURNING *;

-- name: GetPracticeSet :one
SELECT * FROM practice_sets WHERE id = $1 AND user_id = $2;

-- name: GetPracticeSetForUpdate :one
-- Acquire before changing attempts, and retain through scoring and commit.
SELECT * FROM practice_sets WHERE id = $1 AND user_id = $2 FOR UPDATE;

-- name: CountSetUnansweredItems :one
SELECT count(*)::bigint FROM practice_items i
WHERE i.set_id = $1 AND NOT EXISTS (
    SELECT 1 FROM practice_attempts a WHERE a.item_id = i.id
);

-- name: ListDrainedPracticeSets :many
-- Repair sets stranded by an interrupted or older concurrent grader.
SELECT s.id, s.user_id FROM practice_sets s
WHERE s.status IN ('READY', 'IN_PROGRESS')
  AND EXISTS (SELECT 1 FROM practice_items i WHERE i.set_id = s.id)
  AND NOT EXISTS (
    SELECT 1 FROM practice_items i WHERE i.set_id = s.id
      AND (NOT EXISTS (SELECT 1 FROM practice_attempts a WHERE a.item_id = i.id)
           OR EXISTS (SELECT 1 FROM practice_attempts a WHERE a.item_id = i.id
                      AND a.is_correct IS NULL AND a.graded_by IS NULL))
  )
ORDER BY s.created_at, s.id
LIMIT $1;

-- name: ListPracticeSets :many
-- 首页（无游标）；id 作次序 tiebreak 保证与游标页一致的全序。
-- include_bank 为 false 时不返回题库套卷。
SELECT * FROM practice_sets
WHERE user_id = sqlc.arg(user_id) AND (sqlc.arg(include_bank)::bool OR source <> 'BANK')
ORDER BY created_at DESC, id DESC
LIMIT sqlc.arg(lim);

-- name: SetPracticeSetReady :exec
UPDATE practice_sets SET status = 'READY' WHERE id = $1;

-- name: SetPracticeSetInProgress :exec
UPDATE practice_sets SET status = 'IN_PROGRESS' WHERE id = $1 AND status = 'READY';

-- name: FinishPracticeSet :exec
-- 条件完结：已完结的套卷不再覆写（SubmitAnswers 重试/grader 并发完结幂等）
UPDATE practice_sets SET status = 'FINISHED', score = $2, finished_at = now()
WHERE id = $1 AND status != 'FINISHED';

-- name: InsertPracticeItem :exec
INSERT INTO practice_items (set_id, problem_id, mistake_id, seq)
VALUES ($1, $2, $3, $4);

-- name: ListSetItems :many
-- 组卷视图：题目内容 join（答题视图脱敏在应用层做）
SELECT i.id AS item_id, i.seq, i.mistake_id AS source_mistake_id,
       p.id AS problem_id, p.content, p.confidence_score, p.subject_id,
       i.part_label, i.max_score, i.group_seq, p.bank_content_id
FROM practice_items i
JOIN generated_problems p ON p.id = i.problem_id
WHERE i.set_id = $1
ORDER BY i.seq;

-- name: GetSetItem :one
SELECT i.id AS item_id, i.set_id, i.seq, i.mistake_id AS source_mistake_id,
       p.id AS problem_id, p.content, p.subject_id,
       i.part_label, i.max_score, i.group_seq, p.bank_content_id, p.verify_method
FROM practice_items i
JOIN generated_problems p ON p.id = i.problem_id
WHERE i.id = $1;

-- name: ListSetProblemsForMistake :many
-- 答错转错题（ConvertItemToMistake）取源数据
-- 显式列清单（不含 embedding）：NULL embedding 扫不进 pgvector.Vector
SELECT p.id, p.task_id, p.user_id, p.mistake_id, p.content,
       p.confidence_score, p.verify_method, p.status, p.simhash,
       p.created_at, p.sync_seq
FROM practice_items i
JOIN generated_problems p ON p.id = i.problem_id
WHERE i.id = $1;

-- ========== 作答 ==========

-- name: InsertAttempt :one
-- append-only + 幂等：id 为作答 UUID（客户端 attempt_id 或服务端生成），
-- 重复提交 ON CONFLICT 跳过不返行，调用方按 pgx.ErrNoRows 识别为重复作答，
-- 不重复判分、不重复发事件。
INSERT INTO practice_attempts (id, item_id, problem_id, user_id, user_answer, duration_ms)
VALUES ($1, $2, $3, $4, $5, $6)
ON CONFLICT (id) DO NOTHING
RETURNING *;

-- name: UpdateAttemptGrading :exec
-- 判分回写（客观题即时；LLM 判分异步由判分 worker 调用）
UPDATE practice_attempts SET is_correct = $2, graded_by = $3
WHERE id = $1;

-- name: ListPendingAttempts :many
-- 主观题判分 worker：取待 LLM 判分的作答
-- （is_correct IS NULL 且未死信；graded_by='REVIEW' 的死信不再进入判分队列）
-- 不加 FOR UPDATE SKIP LOCKED：grader 在事务外做 LLM 调用（库外网络调用不持锁），
-- autocommit 下 SELECT 完锁即释放，SKIP LOCKED 拦不住多实例重复捞取；
-- 真正的去重锚点是回写侧的 GradeAttemptIfPending 条件 UPDATE（0 行跳过发事件）。
-- 重复代价有界（batchSize=8、30s 轮询）：多实例最多重复烧一次 token，不产生重复判分结果。
SELECT a.id, a.item_id, a.user_id, a.user_answer,
       i.set_id, i.mistake_id AS source_mistake_id, i.max_score,
       p.content, p.subject_id, p.verify_method
FROM practice_attempts a
JOIN practice_items i ON i.id = a.item_id
JOIN generated_problems p ON p.id = a.problem_id
WHERE a.is_correct IS NULL AND a.graded_by IS NULL
ORDER BY a.attempted_at
LIMIT $1;

-- name: GradeAttemptIfPending :execrows
-- 并发安全回写：仅当仍未判分时生效（0 行 = 已被其他实例判过，跳过发事件）
-- score_ratio/rubric 仅部分分判分写入（二值判分为 NULL）
UPDATE practice_attempts SET is_correct = $2, graded_by = $3, grading_comment = $4,
    score_ratio = $5, rubric = $6, provisional = $7
WHERE id = $1 AND is_correct IS NULL;

-- name: MarkAttemptGradeFailed :one
-- 判分失败计数 +1（DB 持久化，重启/多实例安全）；达阈值（$3）同事务转死信 REVIEW。
-- RETURNING 供 worker 判断是否已转死信（转了要检查套卷完结）。
-- is_correct IS NULL 守卫：列取到判分失败的窗口内若已被其他实例判分成功，
-- 失败计数/死信不得覆写已判结果（0 行 = 已判分，调用方按 ErrNoRows 跳过）。
UPDATE practice_attempts
SET grade_retry_count = grade_retry_count + 1,
    grade_last_error = $2,
    graded_by = CASE WHEN grade_retry_count + 1 >= $3 THEN 'REVIEW' ELSE graded_by END
WHERE id = $1 AND is_correct IS NULL
RETURNING grade_retry_count, graded_by;

-- name: ListGradingDeadLetters :many
-- 死信列表：人工复核入口（运维 runbook，见 ARCHITECTURE.md §9.4）
SELECT a.id, a.item_id, a.user_id, a.user_answer, a.grade_retry_count, a.grade_last_error,
       i.set_id, i.mistake_id AS source_mistake_id, p.content
FROM practice_attempts a
JOIN practice_items i ON i.id = a.item_id
JOIN generated_problems p ON p.id = a.problem_id
WHERE a.graded_by = 'REVIEW'
ORDER BY a.attempted_at
LIMIT $1 OFFSET $2;

-- name: CountSetPendingAttempts :one
-- 判分 worker 完结套卷判定：还有几条作答待判（死信不算待判，不阻塞完结）
SELECT count(*)::bigint AS pending
FROM practice_attempts a
JOIN practice_items i ON i.id = a.item_id
WHERE i.set_id = $1 AND a.is_correct IS NULL AND a.graded_by IS NULL;

-- name: CountSetAttemptsGraded :one
-- 算分：分母只计已判分作答（死信未判定不计入，避免拉低/卡死分数）
-- 权重 w = COALESCE(max_score, 1)。有效得分率优先取人工评分、作答得分率，再按对错折算。
-- earned = Σ(w × 有效得分率)，weight = Σw，都只计已判分条目。
SELECT count(*) FILTER (WHERE a.is_correct = true)::bigint AS correct,
       count(*) FILTER (WHERE a.is_correct IS NOT NULL)::bigint AS graded,
       COALESCE(sum(
           COALESCE(i.max_score, 1) * COALESCE(rev.score_ratio, a.score_ratio, CASE WHEN a.is_correct THEN 1.0 ELSE 0.0 END)
       ) FILTER (WHERE a.is_correct IS NOT NULL), 0)::float8 AS earned,
       COALESCE(sum(COALESCE(i.max_score, 1)) FILTER (WHERE a.is_correct IS NOT NULL), 0)::float8 AS weight
FROM practice_attempts a
JOIN practice_items i ON i.id = a.item_id
LEFT JOIN practice_attempt_reviews rev ON rev.attempt_id = a.id
WHERE i.set_id = $1 AND a.user_id = $2;

-- name: ListSetAttempts :many
SELECT a.* FROM practice_attempts a
JOIN practice_items i ON i.id = a.item_id
WHERE i.set_id = $1 AND a.user_id = $2;

-- name: CountSetsCreatedToday :one
-- 生成配额口径：今天创建的套卷数（每次组卷消耗一次生成配额，§9.5）
SELECT count(*)::bigint FROM practice_sets
WHERE user_id = $1 AND created_at >= CURRENT_DATE;

-- name: ListManualBackfillPending :many
-- 人工裁定（graded_by='MANUAL'）后未回灌掌握度的作答（grader 补发 practice.graded）
SELECT a.id, a.user_id, a.is_correct,
       i.mistake_id AS source_mistake_id
FROM practice_attempts a
JOIN practice_items i ON i.id = a.item_id
WHERE a.graded_by = 'MANUAL' AND a.mastery_backfill_at IS NULL AND a.is_correct IS NOT NULL
ORDER BY a.attempted_at
LIMIT $1;

-- name: MarkManualBackfilled :execrows
-- 并发安全：0 行 = 已被其他实例回灌
UPDATE practice_attempts SET mastery_backfill_at = now()
WHERE id = $1 AND mastery_backfill_at IS NULL;

-- name: ListPracticeSetsBefore :many
-- cursor 分页：(created_at, id) 复合游标，避免 OFFSET 深翻页与插入漂移
SELECT * FROM practice_sets
WHERE user_id = sqlc.arg(user_id)
  AND (created_at, id) < (sqlc.arg(created_at)::timestamptz, sqlc.arg(id)::uuid)
  AND (sqlc.arg(include_bank)::bool OR source <> 'BANK')
ORDER BY created_at DESC, id DESC
LIMIT sqlc.arg(lim);

-- name: GetPracticeSetByBankRequest :one
SELECT * FROM practice_sets WHERE user_id = $1 AND bank_request_id = $2;

-- name: InsertBankPracticeSet :one
INSERT INTO practice_sets (
    user_id, title, source, subject_id, status, total_count, time_limit_s,
    bank_paper_id, bank_paper_revision, bank_request_id, bank_request_payload)
VALUES (
    sqlc.arg(user_id), sqlc.arg(title), 'BANK', sqlc.arg(subject_id), 'READY', sqlc.arg(total_count),
    sqlc.narg(time_limit_s), sqlc.narg(bank_paper_id), sqlc.narg(bank_paper_revision),
    sqlc.arg(bank_request_id), sqlc.arg(bank_request_payload))
RETURNING *;

-- name: InsertBankProblem :one
INSERT INTO generated_problems (user_id, subject_id, content, verify_method, status, bank_content_id, bank_revision, bank_meta)
VALUES ($1, $3, $2, 'BANK', 'ACTIVE', $4, $5, $6)
RETURNING id;

-- name: InsertBankPracticeItem :exec
INSERT INTO practice_items (set_id, problem_id, seq, max_score, part_label, group_seq)
VALUES ($1, $2, $3, $4, $5, $6);

-- name: SumSetMaxScore :one
SELECT COALESCE(sum(COALESCE(max_score, 1)), 0)::float8 AS max_total FROM practice_items WHERE set_id = $1;

-- name: ListSetAttemptReviews :many
SELECT r.attempt_id, r.reviewer_id, r.score_ratio, r.comment, r.version
FROM practice_attempt_reviews r
JOIN practice_attempts a ON a.id = r.attempt_id
JOIN practice_items i ON i.id = a.item_id
WHERE i.set_id = $1 AND a.user_id = $2;

-- name: GetAttemptForReview :one
SELECT a.id, a.user_id, i.set_id, s.status::text AS set_status
FROM practice_attempts a
JOIN practice_items i ON i.id = a.item_id
JOIN practice_sets s ON s.id = i.set_id
WHERE a.id = $1;

-- name: InsertAttemptReview :one
INSERT INTO practice_attempt_reviews (attempt_id, reviewer_id, score_ratio, comment, version)
VALUES ($1, $2, $3, $4, 1)
RETURNING attempt_id, reviewer_id, score_ratio, comment, version;

-- name: UpdateAttemptReview :one
UPDATE practice_attempt_reviews
SET reviewer_id = $2, score_ratio = $3, comment = $4, version = version + 1, updated_at = now()
WHERE attempt_id = $1 AND version = $5
RETURNING attempt_id, reviewer_id, score_ratio, comment, version;

-- name: ApplyAttemptReview :exec
UPDATE practice_attempts
SET is_correct = $2, graded_by = 'MANUAL', grading_comment = $3, score_ratio = $4, provisional = false
WHERE id = $1;
