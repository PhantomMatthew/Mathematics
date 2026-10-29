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

-- name: GetAccountDeletedAt :one
-- 账号状态唯一事实源：users.deleted_at（与 org-svc 对账方式一致）。
SELECT deleted_at FROM users WHERE id = $1;

-- name: DeleteDeferredForUser :execrows
DELETE FROM notification_deferred WHERE user_id = $1;

-- name: DeletePreferencesForUser :execrows
DELETE FROM notification_preferences WHERE user_id = $1;

-- name: DeletePushTokensForUser :execrows
DELETE FROM push_tokens WHERE user_id = $1;

-- name: ListDeletedUsersNeedingNotificationCleanup :many
-- sweeper 对账：已注销且仍有延后条目（冷静期内即应清除）；
-- 或冷静期已满（deleted_at <= $1）且仍残留偏好 / 设备令牌（需最终清除）。
SELECT u.id, u.deleted_at
FROM users u
WHERE u.deleted_at IS NOT NULL
  AND (
    EXISTS (SELECT 1 FROM notification_deferred d WHERE d.user_id = u.id)
    OR (u.deleted_at <= $1 AND (
        EXISTS (SELECT 1 FROM notification_preferences p WHERE p.user_id = u.id)
        OR EXISTS (SELECT 1 FROM push_tokens t WHERE t.user_id = u.id)))
  )
LIMIT 200;
