DROP INDEX idx_outbox_pending;
CREATE INDEX idx_outbox_pending ON outbox_events(id) WHERE published_at IS NULL;

ALTER TABLE outbox_events DROP COLUMN IF EXISTS dead_at;
ALTER TABLE outbox_events DROP COLUMN IF EXISTS attempt_count;
