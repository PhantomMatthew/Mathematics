-- name: ListFlaggedProblems :many
-- 举报待审核题（ops 面，ARCHITECTURE.md §9.4）
SELECT id, user_id, content, created_at
FROM generated_problems
WHERE status = 'FLAGGED'
ORDER BY created_at, id
LIMIT $1 OFFSET $2;

-- name: ResolveFlaggedProblem :execrows
-- 仅处理 FLAGGED；UPDATE 触发 sync_seq 刷新，状态变更经 practice_data 下行
UPDATE generated_problems SET status = sqlc.arg(status)::text
WHERE id = $1 AND status = 'FLAGGED';

-- name: GetProblemStatus :one
SELECT status FROM generated_problems WHERE id = $1;

-- name: RequeueDeadLetterAttempt :execrows
-- 死信重排队：清死信标记与失败计数，grader 下轮自动重判；仅限仍未判分的死信
UPDATE practice_attempts
SET graded_by = NULL, grade_retry_count = 0, grade_last_error = NULL
WHERE id = $1 AND graded_by = 'REVIEW' AND is_correct IS NULL;

-- name: GetAttemptGradeState :one
SELECT is_correct, graded_by FROM practice_attempts WHERE id = $1;

-- name: RescoreFinishedSet :exec
-- 套卷完结后死信被重判：按最新判分结果回写成绩（未完结套卷不动，由 FinishPracticeSet 负责）
UPDATE practice_sets SET score = $2
WHERE id = $1 AND status = 'FINISHED' AND score IS DISTINCT FROM $2;
