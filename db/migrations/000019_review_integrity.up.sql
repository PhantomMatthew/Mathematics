-- Writers share the barrier; a pull holds it exclusively until all reads finish.
CREATE FUNCTION guarded_sync_seq(seq_name regclass) RETURNS bigint AS $$
BEGIN
    PERFORM pg_advisory_xact_lock_shared(1296127048, seq_name::oid::integer);
    RETURN nextval(seq_name);
END $$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION bump_sync_seq() RETURNS trigger AS $$
BEGIN
    NEW.sync_seq = guarded_sync_seq(TG_ARGV[0]::regclass);
    RETURN NEW;
END $$ LANGUAGE plpgsql;

ALTER TABLE mistakes ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('mistake_sync_seq');
ALTER TABLE tags ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('mistake_sync_seq');
ALTER TABLE mistake_kps ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('mistake_sync_seq');
ALTER TABLE mistake_tags ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('mistake_sync_seq');
ALTER TABLE review_plans ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('review_sync_seq');
ALTER TABLE review_logs ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('review_sync_seq');
ALTER TABLE generated_problems ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('practice_sync_seq');
ALTER TABLE practice_sets ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('practice_sync_seq');
ALTER TABLE practice_items ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('practice_sync_seq');
ALTER TABLE practice_attempts ALTER COLUMN sync_seq SET DEFAULT guarded_sync_seq('practice_sync_seq');

CREATE TABLE sync_retention (
    scope TEXT PRIMARY KEY,
    min_cursor BIGINT NOT NULL DEFAULT 0 CHECK (min_cursor >= 0)
);
INSERT INTO sync_retention(scope) VALUES ('user_data'), ('review_data'), ('practice_data');

ALTER TABLE mistakes ADD COLUMN ocr_result_applied BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE mistakes ADD COLUMN ocr_confirmed BOOLEAN NOT NULL DEFAULT false;
-- Internal metadata backfill must not manufacture newer content versions.
ALTER TABLE mistakes DISABLE TRIGGER trg_mistakes_touch;
ALTER TABLE mistakes DISABLE TRIGGER trg_mistakes_seq;
UPDATE mistakes SET ocr_result_applied = true, ocr_confirmed = true WHERE ocr_status = 'DONE';
ALTER TABLE mistakes ENABLE TRIGGER trg_mistakes_seq;
ALTER TABLE mistakes ENABLE TRIGGER trg_mistakes_touch;

ALTER TABLE ocr_tasks ADD COLUMN claim_token UUID;
ALTER TABLE ocr_tasks ADD COLUMN claimed_at TIMESTAMPTZ;
ALTER TABLE export_jobs ADD COLUMN claim_token UUID;
ALTER TABLE export_jobs ADD COLUMN claimed_at TIMESTAMPTZ;
CREATE INDEX idx_ocr_processing_lease ON ocr_tasks(claimed_at) WHERE status = 'PROCESSING';
CREATE INDEX idx_export_rendering_lease ON export_jobs(claimed_at) WHERE status = 'RENDERING';
