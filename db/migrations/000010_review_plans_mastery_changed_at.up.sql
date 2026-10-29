-- 000010: mistakes.mastery_changed_at —— 掌握度最近一次变化的时间
-- 用途：stats-svc「每日 mastered」精确口径（替代 updated_at 近似：任何编辑都会 bump updated_at 造成虚高）。
-- 数据归属说明：review_plans 表无 mastery 列（掌握度权威存储在 mistakes.mastery，见 000001；
-- proto 注释亦称 plan 内 mastery 冗余自 mistakes），故本列加在 mistakes 上，
-- 由 review-svc（复习引擎）在掌握度实际变化时维护。

ALTER TABLE mistakes ADD COLUMN mastery_changed_at TIMESTAMPTZ;

-- 回填：当前已 MASTERED 的错题无法得知真实达成时间，以 updated_at 近似；其余 NULL（掌握度未变过）
UPDATE mistakes SET mastery_changed_at = updated_at WHERE mastery = 'MASTERED';

-- 「每日 mastered」按用户 + 达成日期聚合
CREATE INDEX idx_mistakes_mastery_changed ON mistakes(user_id, mastery_changed_at)
    WHERE mastery = 'MASTERED';
