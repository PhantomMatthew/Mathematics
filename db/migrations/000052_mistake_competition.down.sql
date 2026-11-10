DROP TABLE IF EXISTS competition_tag_sync_state;

ALTER TABLE mistakes DROP COLUMN IF EXISTS provenance;

-- 镜像出的竞赛系统标签随词表一起移除（mistake_tags 级联删除）。
DELETE FROM tags WHERE user_id IS NULL AND vocab_code IS NOT NULL;
DROP INDEX IF EXISTS tags_system_vocab_code;
ALTER TABLE tags
    DROP COLUMN IF EXISTS stages,
    DROP COLUMN IF EXISTS vocab_code;
