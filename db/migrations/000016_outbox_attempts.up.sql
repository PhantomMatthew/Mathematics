-- 000016: outbox relay 队头阻塞修复——投递尝试计数 + relay 侧死信
-- 背景：flushOnce 批内遇首个投递失败即中断，一条永久性失败事件（毒消息，
-- 如 payload 超 Kafka message.max.bytes）永远排在批首（ORDER BY occurred_at），
-- 其后所有事件永久饥饿。
-- 取舍：
--   * attempt_count 累计失败次数，超 relay 上限（默认 25）时置 dead_at 移出
--     待投递集合，由人工介入（relay 日志告警关键字「outbox 死信」）。
--   * 死信用时间戳而非 bool：保留死亡时间便于排查；复活只需
--     UPDATE outbox_events SET dead_at = NULL, attempt_count = 0 WHERE event_id = ...。
--   * 部分索引 idx_outbox_pending 谓词同步收紧，保持索引覆盖 pending 查询。

ALTER TABLE outbox_events ADD COLUMN attempt_count INT NOT NULL DEFAULT 0; -- relay 投递失败累计次数
ALTER TABLE outbox_events ADD COLUMN dead_at TIMESTAMPTZ;                   -- 非 NULL = 死信（超尝试上限，移出投递）

DROP INDEX idx_outbox_pending;
CREATE INDEX idx_outbox_pending ON outbox_events(id) WHERE published_at IS NULL AND dead_at IS NULL;
