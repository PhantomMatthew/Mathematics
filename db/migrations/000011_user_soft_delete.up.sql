-- 000011_user_soft_delete.up.sql
-- 用户注销（软删除）支持：users.deleted_at 语义正式启用（ARCHITECTURE.md §11.1）。
-- 说明：users.deleted_at 列自 000001_init 已存在（与 mistakes 等表同期的软删预留），
-- 本迁移用 IF NOT EXISTS 幂等补齐，保证在缺失该列的环境也能建列；
-- 注销 = 置 deleted_at + 吊销全部 refresh token（user-svc DeleteAccount），
-- 定期物理清除不做，留给运营任务。
ALTER TABLE users ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

-- 软删查询过滤（deleted_at IS NULL）走主键/phone 唯一索引已足够，无需额外索引。
