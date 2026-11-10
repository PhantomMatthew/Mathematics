-- 000051: 题库练习（source='BANK'）。题库快照题不来自错题生成：task_id / mistake_id 为空，
-- 改由 bank_content_id + bank_revision 追溯已发布题目修订；bank_meta 存标签 code、知识点与出处（不下发）。
-- 一个小问对应一个练习条目，max_score 为分值（为空按 1 计，旧套卷成绩不变）。
-- practice_attempt_reviews 为教练人工评分，独立于模型判分结果。
ALTER TABLE generated_problems
    ALTER COLUMN task_id DROP NOT NULL,
    ALTER COLUMN mistake_id DROP NOT NULL,
    ADD COLUMN bank_content_id UUID,
    ADD COLUMN bank_revision INTEGER,
    ADD COLUMN bank_meta JSONB
        CHECK (bank_meta IS NULL OR (jsonb_typeof(bank_meta) = 'object' AND octet_length(bank_meta::text) <= 8192)),
    ADD CONSTRAINT generated_problems_provenance CHECK (
        (task_id IS NOT NULL AND mistake_id IS NOT NULL AND bank_content_id IS NULL AND bank_revision IS NULL)
        OR (task_id IS NULL AND mistake_id IS NULL AND bank_content_id IS NOT NULL AND bank_revision > 0)
    );

ALTER TABLE practice_items
    ALTER COLUMN mistake_id DROP NOT NULL,
    ADD COLUMN max_score REAL CHECK (max_score IS NULL OR max_score > 0),
    ADD COLUMN part_label VARCHAR(20),
    ADD COLUMN group_seq SMALLINT;

ALTER TABLE practice_sets
    ADD COLUMN bank_paper_id UUID,
    ADD COLUMN bank_paper_revision INTEGER,
    ADD COLUMN bank_request_id UUID,
    ADD COLUMN bank_request_payload JSONB,
    ADD CONSTRAINT practice_sets_bank_request_unique UNIQUE (user_id, bank_request_id),
    ADD CONSTRAINT practice_sets_bank_paper_pair
        CHECK ((bank_paper_id IS NULL) = (bank_paper_revision IS NULL)),
    ADD CONSTRAINT practice_sets_bank_request_valid CHECK (
        (source <> 'BANK' AND bank_request_id IS NULL AND bank_request_payload IS NULL)
        OR (source = 'BANK' AND bank_request_id IS NOT NULL AND bank_request_payload IS NOT NULL
            AND jsonb_typeof(bank_request_payload) = 'object'
            AND octet_length(bank_request_payload::text) <= 8192)
    );

ALTER TABLE practice_attempts ADD COLUMN provisional BOOLEAN NOT NULL DEFAULT false;

CREATE TABLE practice_attempt_reviews (
    attempt_id  UUID PRIMARY KEY REFERENCES practice_attempts(id) ON DELETE CASCADE,
    reviewer_id UUID NOT NULL,
    score_ratio DOUBLE PRECISION NOT NULL CHECK (score_ratio >= 0 AND score_ratio <= 1),
    comment     TEXT NOT NULL DEFAULT '' CHECK (length(comment) <= 2000),
    version     INTEGER NOT NULL DEFAULT 1 CHECK (version > 0),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    tenant_id   TEXT NOT NULL DEFAULT 'default'
);
