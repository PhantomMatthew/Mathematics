ALTER TABLE assignment_students DROP COLUMN IF EXISTS answer_share_consent_at;

-- 试卷作业在旧结构中无法表示（kp_id NOT NULL），回滚时删除（学生分发记录与提醒级联删除）。
DELETE FROM assignments WHERE kind = 'bank_paper';

ALTER TABLE assignments
    DROP CONSTRAINT IF EXISTS assignments_kind_reference,
    DROP COLUMN IF EXISTS answer_review_enabled,
    DROP COLUMN IF EXISTS bank_paper_title,
    DROP COLUMN IF EXISTS bank_paper_revision,
    DROP COLUMN IF EXISTS bank_paper_id,
    DROP COLUMN IF EXISTS kind,
    ALTER COLUMN kp_id SET NOT NULL;
