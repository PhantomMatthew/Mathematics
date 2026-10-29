DROP INDEX IF EXISTS idx_attempts_backfill;
ALTER TABLE practice_attempts DROP COLUMN IF EXISTS mastery_backfill_at;
-- 注意：PostgreSQL 不支持删除枚举值，practice_status 的 'FAILED' 保留（无害）。
