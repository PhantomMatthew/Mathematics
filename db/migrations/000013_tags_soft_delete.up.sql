-- 000013: tags 软删除（对齐 mistakes 范式）
-- 背景：DeleteTag 原为硬删，已删标签不会以 delete 事件进入其他设备的 pull 序列，
-- 多设备一致性存在缺口（ARCHITECTURE.md v1.6「协议层已知限制」）。
-- 加 deleted_at 后：删除 = UPDATE 置位（trg_tags_seq 触发器随之刷新 sync_seq），
-- 下行以 op="delete" 出现在同一序列，客户端按 §5.2 常规删除事件处理。
ALTER TABLE tags ADD COLUMN deleted_at TIMESTAMPTZ;

-- 标签行读路径走主键或 (user_id, sync_seq) 既有索引，软删过滤无需额外索引。
