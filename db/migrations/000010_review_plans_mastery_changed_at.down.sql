DROP INDEX IF EXISTS idx_mistakes_mastery_changed;
ALTER TABLE mistakes DROP COLUMN IF EXISTS mastery_changed_at;
