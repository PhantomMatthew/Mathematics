-- name: GetNotificationPreferences :one
SELECT * FROM notification_preferences
WHERE user_id = $1;

-- name: UpsertNotificationPreferences :one
-- 整体替换：所有字段以请求为准。
INSERT INTO notification_preferences (
    user_id, review_enabled, assignment_enabled, system_enabled,
    quiet_start, quiet_end, quiet_timezone
) VALUES ($1, $2, $3, $4, $5, $6, $7)
ON CONFLICT (user_id) DO UPDATE
SET review_enabled = EXCLUDED.review_enabled,
    assignment_enabled = EXCLUDED.assignment_enabled,
    system_enabled = EXCLUDED.system_enabled,
    quiet_start = EXCLUDED.quiet_start,
    quiet_end = EXCLUDED.quiet_end,
    quiet_timezone = EXCLUDED.quiet_timezone,
    updated_at = now()
RETURNING *;

-- name: InsertDeferredNotification :exec
INSERT INTO notification_deferred (user_id, category, title, body, data, deliver_at, expires_at)
VALUES ($1, $2, $3, $4, $5, $6, $7);

-- name: ClaimDueDeferredNotifications :many
-- 认领即删除（at-most-once，与复习提醒 worker 语义一致）；SKIP LOCKED 支持多实例。
DELETE FROM notification_deferred
WHERE id IN (
    SELECT d.id FROM notification_deferred d
    WHERE d.deliver_at <= $1
    ORDER BY d.deliver_at
    LIMIT $2
    FOR UPDATE SKIP LOCKED
)
RETURNING *;
