-- 000007: outbox 事件持久化 Kafka 消息 key
-- 背景：PublishTx 接收 key（user_id，Hash 分区保序的依据）但从未落库，
-- relay 只能以空 key 投递 → 同用户事件被随机分散到各分区，消费侧无法保证
-- 同用户事件有序（§5.2 掌握度回灌顺序依赖该保证）。

ALTER TABLE outbox_events ADD COLUMN message_key TEXT; -- Kafka 消息 key（通常为 user_id，可空）
