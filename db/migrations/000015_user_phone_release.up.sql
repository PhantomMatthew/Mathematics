-- 000015_user_phone_release.up.sql
-- 手机号放号重注册 + 注销冷静期（ARCHITECTURE.md §11.1）：
-- 软删行不再占用手机号，活跃行号码仍唯一。
--   - 冷静期内（USER_DELETE_COOLING_DAYS，缺省 15 天）登录可确认恢复原账号
--   - 超过冷静期视为放号：同号码可注册全新账号（新 user_id），老软删行原样保留
--     （物理清除是运营任务，见 000011）
-- 实现：全表唯一约束 users_phone_key（000001 内联 UNIQUE）→ 部分唯一索引。
ALTER TABLE users DROP CONSTRAINT users_phone_key;

-- 活跃行（deleted_at IS NULL）号码唯一；软删行不参与，可多行同号共存。
-- phone 可空：NULL 在唯一索引中天然互不相等，不受影响。
CREATE UNIQUE INDEX users_phone_active_key ON users(phone) WHERE deleted_at IS NULL;
