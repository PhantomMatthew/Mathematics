-- 000013 down：摘除 tags.deleted_at（软删期间产生的 tombstone 随列一并丢弃，
-- 回滚后这些标签对读路径重新可见——与 000001 硬删语义一致，可接受）。
ALTER TABLE tags DROP COLUMN IF EXISTS deleted_at;
