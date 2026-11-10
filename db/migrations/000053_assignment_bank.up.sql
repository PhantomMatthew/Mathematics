-- 000053: 题库试卷作业。kind='bank_paper' 时不挂知识点，改为引用已发布试卷修订并冗余标题；
-- answer_review_enabled 开启后，教练须经学生对该次作业的同意（answer_share_consent_at）才能查看作答并人工评分。
ALTER TABLE assignments
    ALTER COLUMN kp_id DROP NOT NULL,
    ADD COLUMN kind TEXT NOT NULL DEFAULT 'kp_variant' CHECK (kind IN ('kp_variant','bank_paper')),
    ADD COLUMN bank_paper_id UUID,
    ADD COLUMN bank_paper_revision INTEGER,
    ADD COLUMN bank_paper_title VARCHAR(160),
    ADD COLUMN answer_review_enabled BOOLEAN NOT NULL DEFAULT false,
    ADD CONSTRAINT assignments_kind_reference CHECK (
        (kind = 'kp_variant' AND kp_id IS NOT NULL
            AND bank_paper_id IS NULL AND bank_paper_revision IS NULL AND bank_paper_title IS NULL)
        OR (kind = 'bank_paper' AND kp_id IS NULL
            AND bank_paper_id IS NOT NULL AND bank_paper_revision > 0 AND bank_paper_title IS NOT NULL)
    );

ALTER TABLE assignment_students ADD COLUMN answer_share_consent_at TIMESTAMPTZ;
