DROP TABLE IF EXISTS user_curricula;
DROP TABLE IF EXISTS kp_mappings;
DROP INDEX IF EXISTS idx_kp_curriculum;
ALTER TABLE knowledge_points DROP COLUMN IF EXISTS curriculum_id;
DROP TABLE IF EXISTS curricula;
