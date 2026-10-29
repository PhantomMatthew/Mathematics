-- 000014 down：摘除 catalog 变更日志（回滚后 catalog pull 回退为全量快照语义）
DROP TABLE IF EXISTS catalog_changes;
