DROP INDEX idx_export_rendering_lease;
DROP INDEX idx_ocr_processing_lease;
ALTER TABLE export_jobs DROP COLUMN claimed_at, DROP COLUMN claim_token;
ALTER TABLE ocr_tasks DROP COLUMN claimed_at, DROP COLUMN claim_token;
ALTER TABLE mistakes DROP COLUMN ocr_confirmed, DROP COLUMN ocr_result_applied;
DROP TABLE sync_retention;

ALTER TABLE mistakes ALTER COLUMN sync_seq SET DEFAULT nextval('mistake_sync_seq');
ALTER TABLE tags ALTER COLUMN sync_seq SET DEFAULT nextval('mistake_sync_seq');
ALTER TABLE mistake_kps ALTER COLUMN sync_seq SET DEFAULT nextval('mistake_sync_seq');
ALTER TABLE mistake_tags ALTER COLUMN sync_seq SET DEFAULT nextval('mistake_sync_seq');
ALTER TABLE review_plans ALTER COLUMN sync_seq SET DEFAULT nextval('review_sync_seq');
ALTER TABLE review_logs ALTER COLUMN sync_seq SET DEFAULT nextval('review_sync_seq');
ALTER TABLE generated_problems ALTER COLUMN sync_seq SET DEFAULT nextval('practice_sync_seq');
ALTER TABLE practice_sets ALTER COLUMN sync_seq SET DEFAULT nextval('practice_sync_seq');
ALTER TABLE practice_items ALTER COLUMN sync_seq SET DEFAULT nextval('practice_sync_seq');
ALTER TABLE practice_attempts ALTER COLUMN sync_seq SET DEFAULT nextval('practice_sync_seq');
CREATE OR REPLACE FUNCTION bump_sync_seq() RETURNS trigger AS $$
BEGIN
    NEW.sync_seq = nextval(TG_ARGV[0]);
    RETURN NEW;
END $$ LANGUAGE plpgsql;
DROP FUNCTION guarded_sync_seq(regclass);
