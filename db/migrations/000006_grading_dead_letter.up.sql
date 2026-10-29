-- 000006: 主观题判分持久故障出口（死信）
-- 背景：判分 worker 原重试计数在进程内存，重启清零反复打 LLM API；
-- 持久故障的作答永远卡在 is_correct NULL（套卷永不完结、客户端永远「判分中」）。
-- 方案：DB 持久化重试计数（多实例/重启安全），达阈值置 graded_by='REVIEW' 死信，
-- 判分队列与待判计数排除死信，套卷可完结；人工复核经 runbook SQL 处理（ARCHITECTURE.md §9.4）。

ALTER TABLE practice_attempts
    ADD COLUMN grade_retry_count SMALLINT NOT NULL DEFAULT 0,  -- LLM 判分失败次数
    ADD COLUMN grade_last_error  TEXT;                          -- 最近一次失败原因（排障）

COMMENT ON COLUMN practice_attempts.graded_by IS 'AUTO 客观即时 / LLM 主观模型 / REVIEW 死信待人工 / MANUAL 人工裁定';

-- 死信列表查询（运维复核入口）
CREATE INDEX idx_attempts_grading_dead ON practice_attempts(graded_by) WHERE graded_by = 'REVIEW';
