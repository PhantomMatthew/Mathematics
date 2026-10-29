-- 000003_practice_set_link.down.sql
ALTER TABLE generation_tasks DROP COLUMN IF EXISTS retry_count;
DROP INDEX IF EXISTS idx_gen_tasks_set;
ALTER TABLE generation_tasks DROP COLUMN IF EXISTS practice_set_id;
