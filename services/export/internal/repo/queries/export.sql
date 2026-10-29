-- ========== 导出任务队列（export_jobs，见 db/migrations/000005） ==========

-- name: CreateExportJob :one
INSERT INTO export_jobs (id, user_id, type, filters, options)
VALUES ($1, $2, $3, $4, $5)
RETURNING *;

-- name: ClaimExportJob :one
-- worker 抢任务：多实例并发安全（SKIP LOCKED），PENDING → RENDERING
UPDATE export_jobs SET status = 'RENDERING', claim_token = gen_random_uuid(), claimed_at = now()
WHERE id = (
    SELECT id FROM export_jobs
    WHERE status = 'PENDING'
    ORDER BY created_at
    FOR UPDATE SKIP LOCKED
    LIMIT 1
)
RETURNING *;

-- name: RecoverExportJobs :exec
UPDATE export_jobs SET status = 'PENDING', claim_token = NULL, claimed_at = NULL
WHERE status = 'RENDERING' AND (claimed_at IS NULL OR claimed_at < now() - interval '10 minutes');

-- name: GetExportJob :one
SELECT * FROM export_jobs WHERE id = $1 AND user_id = $2;

-- name: ListExportJobs :many
SELECT * FROM export_jobs
WHERE user_id = $1
ORDER BY created_at DESC
LIMIT $2 OFFSET $3;

-- name: MarkExportJobDone :exec
UPDATE export_jobs
SET status = 'DONE', download_url = $2, page_count = $3, finished_at = now()
WHERE id = $1 AND claim_token = $4 AND status = 'RENDERING';

-- name: MarkExportJobFailed :exec
UPDATE export_jobs
SET status = 'FAILED', error = $2, finished_at = now()
WHERE id = $1 AND claim_token = $3 AND status = 'RENDERING';
