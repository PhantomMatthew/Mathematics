DROP INDEX IF EXISTS idx_mistake_tags_tag;
DROP INDEX IF EXISTS idx_tags_user_lower_name;
DROP INDEX IF EXISTS idx_mistakes_user_created;
DROP INDEX IF EXISTS idx_kp_name_trgm;
DROP INDEX IF EXISTS idx_mistakes_stem_latex_trgm;
DROP INDEX IF EXISTS idx_mistakes_my_answer_trgm;
DROP INDEX IF EXISTS idx_mistakes_analysis_trgm;
-- 归档状态随列一并丢失；pg_trgm 扩展由 000001 创建，此处不卸载
ALTER TABLE mistakes DROP COLUMN IF EXISTS archived_at;
