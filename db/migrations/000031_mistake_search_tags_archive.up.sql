-- 000031: 错题搜索 / 标签约束 / 归档
-- 1) 归档：mistakes.archived_at（NULL = 未归档）。随 mistake 实体同步（下行 payload 增 archived_at，
--    上行 payload 增可选 archived 布尔，缺省 = 不改动，旧客户端 push 不会误取消归档）。
-- 2) 搜索：选用 pg_trgm + ILIKE（中文友好，无需分词器；写放大与索引体积是代价，见 ARCHITECTURE.md §6.1）。
--    stem_text 的 trgm 索引已在 000001 建立，这里补 analysis / my_answer / stem_latex 与知识点名称。
-- 3) 标签：应用层事务内校验（每用户 ≤50、名称大小写不敏感去重），此处仅建支撑索引，
--    不加唯一约束——存量数据可能已有重名，强加唯一索引会使迁移失败。
CREATE EXTENSION IF NOT EXISTS "pg_trgm";

ALTER TABLE mistakes ADD COLUMN archived_at TIMESTAMPTZ;

CREATE INDEX idx_mistakes_analysis_trgm ON mistakes USING GIN((content->>'analysis') gin_trgm_ops);
CREATE INDEX idx_mistakes_my_answer_trgm ON mistakes USING GIN((content->>'my_answer') gin_trgm_ops);
CREATE INDEX idx_mistakes_stem_latex_trgm ON mistakes USING GIN((content->>'stem_latex') gin_trgm_ops);
CREATE INDEX idx_kp_name_trgm ON knowledge_points USING GIN(name gin_trgm_ops);

-- keyset 分页（user_id, created_at DESC, id DESC）的无 subject 过滤路径
CREATE INDEX idx_mistakes_user_created ON mistakes(user_id, created_at DESC, id DESC) WHERE deleted_at IS NULL;

-- 标签：按名称大小写不敏感查重 / 按标签反查错题 / 删除标签时批量摘除
CREATE INDEX idx_tags_user_lower_name ON tags(user_id, lower(name)) WHERE deleted_at IS NULL;
CREATE INDEX idx_mistake_tags_tag ON mistake_tags(tag_id) WHERE deleted_at IS NULL;
