-- name: GetCompetitionTagSyncState :one
SELECT last_updated_at, last_id FROM competition_tag_sync_state WHERE id = 1;

-- name: AdvanceCompetitionTagSyncState :exec
UPDATE competition_tag_sync_state
SET last_updated_at = $1, last_id = $2, updated_at = now()
WHERE id = 1;

-- name: UpsertCompetitionSystemTag :one
-- clear_deleted 为 true 时摘掉墓碑（标签重新启用）。已弃用或禁用的标签不走这条清除，
-- 由 SoftDeleteCompetitionSystemTag 用 coalesce 保留原删除时间。
INSERT INTO tags (id, user_id, name, type, sort_order, vocab_code, stages)
VALUES ($1, NULL, $2, $3, $4, $5, $6)
ON CONFLICT (id) DO UPDATE
SET name = EXCLUDED.name,
    type = EXCLUDED.type,
    sort_order = EXCLUDED.sort_order,
    vocab_code = EXCLUDED.vocab_code,
    stages = EXCLUDED.stages,
    deleted_at = CASE WHEN sqlc.arg(clear_deleted)::bool THEN NULL ELSE tags.deleted_at END
RETURNING id;

-- name: SoftDeleteCompetitionSystemTag :exec
UPDATE tags
SET deleted_at = coalesce(deleted_at, now())
WHERE id = $1 AND user_id IS NULL;
