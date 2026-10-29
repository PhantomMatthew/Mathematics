-- 000015_user_phone_release.down.sql
-- 回滚为 000001 的全表唯一约束。
-- 注意：若回滚时同一手机号已存在多行（放号重注册产生的新活跃行 + 老软删行），
-- 重新加全表唯一约束会失败——需先由运营清理软删重复行。
-- IF EXISTS 防御：sqlc schema 重放按字典序先执行 down 再执行 up。
DROP INDEX IF EXISTS users_phone_active_key;
ALTER TABLE users DROP CONSTRAINT IF EXISTS users_phone_key;
ALTER TABLE users ADD CONSTRAINT users_phone_key UNIQUE (phone);
