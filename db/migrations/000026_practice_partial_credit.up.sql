-- 过程分/部分分：得分率与得分点明细均为增量可空列，旧记录保持 NULL（按 is_correct 全对/全错计）。
ALTER TABLE practice_attempts
    ADD COLUMN score_ratio DOUBLE PRECISION CHECK (score_ratio IS NULL OR (score_ratio >= 0 AND score_ratio <= 1)),
    ADD COLUMN rubric JSONB;
