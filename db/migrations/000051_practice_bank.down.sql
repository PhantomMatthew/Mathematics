DROP TABLE IF EXISTS practice_attempt_reviews;

-- 题库套卷与快照题在旧结构中无法表示（mistake_id / task_id NOT NULL），回滚时删除。
DELETE FROM practice_attempts
    WHERE item_id IN (
        SELECT pi.id FROM practice_items pi
        LEFT JOIN practice_sets ps ON ps.id = pi.set_id
        WHERE pi.mistake_id IS NULL OR ps.source = 'BANK'
    );
DELETE FROM practice_items
    WHERE mistake_id IS NULL
       OR set_id IN (SELECT id FROM practice_sets WHERE source = 'BANK');
DELETE FROM practice_sets WHERE source = 'BANK';
DELETE FROM generated_problems WHERE bank_content_id IS NOT NULL OR task_id IS NULL OR mistake_id IS NULL;

ALTER TABLE practice_attempts DROP COLUMN IF EXISTS provisional;

ALTER TABLE practice_sets
    DROP CONSTRAINT IF EXISTS practice_sets_bank_request_valid,
    DROP CONSTRAINT IF EXISTS practice_sets_bank_paper_pair,
    DROP CONSTRAINT IF EXISTS practice_sets_bank_request_unique,
    DROP COLUMN IF EXISTS bank_request_payload,
    DROP COLUMN IF EXISTS bank_request_id,
    DROP COLUMN IF EXISTS bank_paper_revision,
    DROP COLUMN IF EXISTS bank_paper_id;

ALTER TABLE practice_items
    DROP COLUMN IF EXISTS group_seq,
    DROP COLUMN IF EXISTS part_label,
    DROP COLUMN IF EXISTS max_score,
    ALTER COLUMN mistake_id SET NOT NULL;

ALTER TABLE generated_problems
    DROP CONSTRAINT IF EXISTS generated_problems_provenance,
    DROP COLUMN IF EXISTS bank_meta,
    DROP COLUMN IF EXISTS bank_revision,
    DROP COLUMN IF EXISTS bank_content_id,
    ALTER COLUMN mistake_id SET NOT NULL,
    ALTER COLUMN task_id SET NOT NULL;
