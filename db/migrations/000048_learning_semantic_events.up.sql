ALTER TABLE learning_analytics_preferences ADD COLUMN events_policy_version TEXT NOT NULL DEFAULT ''
    CHECK (events_policy_version IN ('','material-open-v1'));

CREATE TABLE learning_semantic_events (
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    id UUID NOT NULL,
    device_id UUID NOT NULL,
    consent_revision BIGINT NOT NULL CHECK (consent_revision >= 0),
    kind TEXT NOT NULL CHECK (kind = 'material.opened'),
    source_id UUID NOT NULL REFERENCES priority_learning_documents(id) ON DELETE CASCADE,
    occurred_at TIMESTAMPTZ NOT NULL,
    recorded_at TIMESTAMPTZ NOT NULL,
    clock_adjusted BOOLEAN NOT NULL DEFAULT false,
    fingerprint TEXT NOT NULL,
    PRIMARY KEY (user_id,id)
);
CREATE INDEX learning_semantic_events_retention ON learning_semantic_events(recorded_at);
CREATE INDEX learning_semantic_events_source ON learning_semantic_events(source_id);

CREATE FUNCTION erase_optional_learning_events() RETURNS trigger AS $$
BEGIN
    IF NOT NEW.enabled OR NEW.events_policy_version <> 'material-open-v1' THEN
        DELETE FROM learning_semantic_events WHERE user_id=NEW.user_id;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;
CREATE TRIGGER learning_events_consent AFTER UPDATE OF enabled,events_policy_version
    ON learning_analytics_preferences FOR EACH ROW EXECUTE FUNCTION erase_optional_learning_events();
