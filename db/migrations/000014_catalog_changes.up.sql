-- 000014: catalog 变更日志（catalog 域增量 diff，SYNC_PROTOCOL.md §5.3）
-- 背景：knowledge-svc CatalogPull 原先永远全量快照下发。seedctl apply 是唯一写入路径，
-- 变更集合在 apply 时已知——同事务按 catalog_meta.version 分组记入本表，
-- pull(version=N) 且日志完整覆盖 (N, 当前] 时只下发 diff（同实体多行取最终态）；
-- 日志被裁剪或断层（含本表为空的旧库）自动回退全量快照。
CREATE TABLE catalog_changes (
    id          BIGSERIAL PRIMARY KEY,
    version     BIGINT      NOT NULL,            -- 分组键：一次 seedctl apply 的所有变更记在新版本号下
    entity_type VARCHAR(20) NOT NULL,            -- subject / knowledge_point / knowledge_edge
    entity_id   TEXT        NOT NULL,            -- 主键十进制字符串（对齐同步协议 entity_id）
    op          VARCHAR(10) NOT NULL CHECK (op IN ('upsert', 'delete')),
    changed_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_catalog_changes_version ON catalog_changes(version);

-- payload 不落库：下发时 upsert 实体按当前库状态物化（与全量快照同一 marshal 路径，
-- 自动获得跨版本最终态；已删除 / deprecated / 未审核的实体转为 delete 事件）。
-- 裁剪策略：seedctl apply 提交后保留最近 50 个版本（SEEDCTL_CATALOG_LOG_KEEP_VERSIONS 可调）。
