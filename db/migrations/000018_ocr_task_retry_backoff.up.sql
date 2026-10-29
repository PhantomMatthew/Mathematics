-- 000018: OCR 任务重试退避——ocr_tasks.next_retry_at
-- 背景：失败回队后立即可被认领（worker 每 2s 一轮），供应商故障期间重试空转
-- 烧配额、刷日志；熔断打开时任务反复认领-失败还会把 retry_count 烧完误成死信。
-- 取舍：
--   * 失败回队按指数退避设 next_retry_at（30s/2m/8m，见 ocr.sql
--     FailOrRequeueOcrTask），retry_count 语义不变；
--   * ErrCircuitOpen 走 RequeueOcrTaskAfterCooldown 延迟回队但不增 retry_count
--     ——熔断冷却不烧重试预算；
--   * 用时间戳而非间隔秒数：worker 无需感知退避策略，ClaimOcrTask 只比较 now()。

ALTER TABLE ocr_tasks ADD COLUMN next_retry_at TIMESTAMPTZ; -- 下次可认领时间（退避/熔断冷却），NULL = 立即可认领
