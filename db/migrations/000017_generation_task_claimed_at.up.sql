-- 生成任务认领时间戳：worker 抢任务（ClaimGenerationTask 置 GENERATING）时记录 claimed_at，
-- 供僵尸回收（GENERATING 超时 → 回队 PENDING，见 generation.sql RequeueStaleGenerationTasks）。
ALTER TABLE generation_tasks ADD COLUMN claimed_at TIMESTAMPTZ;

-- 存量僵尸行（迁移前已卡 GENERATING 的任务无 claimed_at）按创建时间兜底回填，
-- 使回收查询对历史卡死任务同样生效
UPDATE generation_tasks SET claimed_at = created_at WHERE status = 'GENERATING';
