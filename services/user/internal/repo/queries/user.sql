-- user-svc 查询：users / sms_codes / refresh_tokens（db/migrations 000001 + 000005）

-- ========== 短信验证码 ==========

-- name: LatestSmsCode :one
SELECT * FROM sms_codes
WHERE phone = $1
ORDER BY created_at DESC
LIMIT 1;

-- name: InsertSmsCode :one
INSERT INTO sms_codes (phone, code, expires_at)
VALUES ($1, $2, $3)
RETURNING *;

-- name: IncrementSmsAttempts :exec
UPDATE sms_codes SET attempts = attempts + 1 WHERE id = $1;

-- name: ConsumeSmsCode :execrows
-- 消费原子化（对齐 refresh 轮换 ConsumeRefreshToken 模式，防并发窗口）：
-- 仅未消费才置位，影响行数=1 是登录继续的唯一成功凭证；
-- 并发下同验证码必只有一方胜出，落败方按 CODE_CONSUMED 处理。
UPDATE sms_codes SET consumed_at = now()
WHERE id = $1 AND consumed_at IS NULL;

-- name: UnconsumeSmsCode :exec
-- 冷静期提示路径（Login 返回 ACCOUNT_COOLING 等用户确认）回滚消费：
-- 用户以同一验证码 confirm_restore=true 重试必须仍能通过
UPDATE sms_codes SET consumed_at = NULL WHERE id = $1;

-- ========== 用户 ==========

-- name: CreateUserByPhone :one
-- 新注册（含放号重注册）：插入新行。活跃号码唯一由部分唯一索引
-- users_phone_active_key（迁移 000015）保证；软删行不占号，无需 ON CONFLICT。
INSERT INTO users (phone)
VALUES ($1)
RETURNING *;

-- name: GetUserByID :one
SELECT * FROM users
WHERE id = $1 AND deleted_at IS NULL;

-- name: GetActiveUserByPhone :one
-- 登录取活跃行（同一号码可能有多行软删历史，迁移 000015 起）
SELECT * FROM users
WHERE phone = $1 AND deleted_at IS NULL;

-- name: GetLatestDeletedUserByPhone :one
-- 冷静期判定取最近一条软删行；无软删行返回空
SELECT * FROM users
WHERE phone = $1 AND deleted_at IS NOT NULL
ORDER BY deleted_at DESC
LIMIT 1;

-- name: RestoreUser :one
-- 冷静期内恢复账号：清除 deleted_at；已恢复/不存在时返回空结果
UPDATE users SET deleted_at = NULL, updated_at = now()
WHERE id = $1 AND deleted_at IS NOT NULL
RETURNING *;

-- name: SoftDeleteUser :one
-- 用户注销：软删除（置 deleted_at）；已删时返回空结果，调用方按幂等成功处理
UPDATE users SET deleted_at = now()
WHERE id = $1 AND deleted_at IS NULL
RETURNING id;

-- name: UpdateUserProfile :one
-- set_avatar=true 时以 avatar_key 覆盖（NULL=清除）并同时清空遗留 avatar_url
UPDATE users SET
    nickname   = COALESCE(sqlc.narg(nickname), nickname),
    grade      = COALESCE(sqlc.narg(grade), grade),
    avatar_key = CASE WHEN sqlc.arg(set_avatar)::bool THEN sqlc.narg(avatar_key)::text ELSE avatar_key END,
    avatar_url = CASE WHEN sqlc.arg(set_avatar)::bool THEN NULL ELSE avatar_url END
WHERE id = sqlc.arg(id) AND deleted_at IS NULL
RETURNING *;

-- name: ClearUserAvatarKey :exec
-- 注销时清除头像 key（对象随后 best-effort 删除，避免冷静期恢复后指向已删对象）
UPDATE users SET avatar_key = NULL WHERE id = $1;

-- ========== refresh token 轮换/吊销 ==========

-- name: InsertRefreshToken :exec
INSERT INTO refresh_tokens (jti, user_id, device_id, expires_at)
VALUES ($1, $2, $3, $4);

-- name: GetRefreshToken :one
SELECT * FROM refresh_tokens WHERE jti = $1;

-- name: ConsumeRefreshToken :execrows
-- 轮换原子化（防并发窗口，原「先查后改」竞态）：仅未吊销且未过期才置位，
-- 影响行数=1 是继续签发的唯一成功凭证；并发下同 token 必只有一方胜出。
UPDATE refresh_tokens SET revoked_at = now()
WHERE jti = $1 AND revoked_at IS NULL AND expires_at > now();

-- name: RevokeRefreshToken :exec
UPDATE refresh_tokens SET revoked_at = now()
WHERE jti = $1 AND revoked_at IS NULL;

-- name: RevokeRefreshTokensByDevice :exec
UPDATE refresh_tokens SET revoked_at = now()
WHERE user_id = $1 AND device_id = $2 AND revoked_at IS NULL;

-- name: RevokeRefreshTokensByUser :exec
-- 用户注销：吊销该用户全部设备的 refresh token
UPDATE refresh_tokens SET revoked_at = now()
WHERE user_id = $1 AND revoked_at IS NULL;
