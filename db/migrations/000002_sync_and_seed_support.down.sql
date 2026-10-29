-- 000002_sync_and_seed_support.down.sql
DROP TABLE IF EXISTS processed_events;
DROP TABLE IF EXISTS outbox_events;
DROP TABLE IF EXISTS push_tokens;
DROP TABLE IF EXISTS catalog_meta;
DROP INDEX IF EXISTS idx_ke_from_reviewed;
DROP INDEX IF EXISTS idx_ke_to_reviewed;
ALTER TABLE knowledge_edges DROP COLUMN IF EXISTS reviewed_by,
                            DROP COLUMN IF EXISTS reviewed,
                            DROP COLUMN IF EXISTS source;
ALTER TABLE knowledge_points DROP COLUMN IF EXISTS deprecated,
                             DROP COLUMN IF EXISTS code;

DROP TRIGGER IF EXISTS trg_gen_problems_seq ON generated_problems;
DROP TRIGGER IF EXISTS trg_practice_attempts_seq ON practice_attempts;
DROP TRIGGER IF EXISTS trg_practice_sets_seq ON practice_sets;
ALTER TABLE practice_attempts  DROP COLUMN IF EXISTS sync_seq;
ALTER TABLE practice_items     DROP COLUMN IF EXISTS sync_seq;
ALTER TABLE practice_sets      DROP COLUMN IF EXISTS sync_seq;
ALTER TABLE generated_problems DROP COLUMN IF EXISTS sync_seq;
DROP SEQUENCE IF EXISTS practice_sync_seq;

DROP TRIGGER IF EXISTS trg_review_plans_seq ON review_plans;
ALTER TABLE review_logs  DROP COLUMN IF EXISTS sync_seq;
ALTER TABLE review_plans DROP COLUMN IF EXISTS sync_seq;
DROP SEQUENCE IF EXISTS review_sync_seq;

DROP TABLE IF EXISTS processed_mutations;
DROP TRIGGER IF EXISTS trg_tags_seq ON tags;
DROP TRIGGER IF EXISTS trg_mistakes_seq ON mistakes;
DROP FUNCTION IF EXISTS bump_sync_seq;
ALTER TABLE mistake_tags DROP COLUMN IF EXISTS sync_seq;
ALTER TABLE mistake_kps  DROP COLUMN IF EXISTS sync_seq;
ALTER TABLE tags         DROP COLUMN IF EXISTS sync_seq;
ALTER TABLE mistakes     DROP COLUMN IF EXISTS sync_seq;
DROP SEQUENCE IF EXISTS mistake_sync_seq;
