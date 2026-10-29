-- name: UpsertPushToken :one
-- 同一 (device_id, platform) 重复注册覆盖旧记录（换账号登录时令牌归属随之切换）。
INSERT INTO push_tokens (user_id, device_id, platform, token)
VALUES ($1, $2, $3, $4)
ON CONFLICT (device_id, platform) DO UPDATE
SET user_id = EXCLUDED.user_id,
    token = EXCLUDED.token,
    updated_at = now()
RETURNING *;

-- name: DeletePushToken :execrows
DELETE FROM push_tokens
WHERE device_id = $1 AND platform = $2 AND user_id = $3;

-- name: DeletePushTokensForDevice :exec
-- 注册新令牌前清除该设备的全部旧归属和旧通道，避免换号或 APNs/FCM 切换后重复投递。
DELETE FROM push_tokens
WHERE device_id = $1;

-- name: ListPushTokensByUser :many
SELECT * FROM push_tokens
WHERE user_id = $1
ORDER BY created_at;
