-- 000008: practice 两处缺口补齐
-- ① practice_status 加 FAILED：生成全失败/超时套卷的终态（原来永远卡在 GENERATING）
-- ② practice_attempts.mastery_backfill_at：死信人工裁定（MANUAL）后的掌握度补回灌标记
--    NULL = 待回灌；grader 轮询补发 practice.graded 后置位

ALTER TYPE practice_status ADD VALUE IF NOT EXISTS 'FAILED';

ALTER TABLE practice_attempts ADD COLUMN mastery_backfill_at TIMESTAMPTZ;
CREATE INDEX idx_attempts_backfill ON practice_attempts(graded_by)
    WHERE graded_by = 'MANUAL' AND mastery_backfill_at IS NULL;
