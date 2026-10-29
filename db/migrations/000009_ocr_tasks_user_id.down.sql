DROP INDEX IF EXISTS idx_ocr_tasks_user;
ALTER TABLE ocr_tasks DROP COLUMN IF EXISTS user_id;
