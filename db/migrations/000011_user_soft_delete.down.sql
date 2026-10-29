-- 000011_user_soft_delete.down.sql
-- 回滚说明：users.deleted_at 列归属 000001_init（up 仅幂等补齐），
-- 此处不 DROP COLUMN，避免破坏 000001 建立的 schema 契约；
-- 需要撤销注销语义时，清空数据即可：
UPDATE users SET deleted_at = NULL WHERE deleted_at IS NOT NULL;
