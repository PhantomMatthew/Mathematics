ALTER TABLE learning_analytics_preferences
    ADD COLUMN mnemonic_recall_policy_version TEXT NOT NULL DEFAULT ''
        CHECK (mnemonic_recall_policy_version IN ('','mnemonic-recall-v1'));

CREATE TABLE learning_mnemonic_recalls (
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    id UUID NOT NULL,
    device_id UUID NOT NULL,
    consent_revision BIGINT NOT NULL CHECK (consent_revision >= 0),
    content_id UUID NOT NULL REFERENCES knowledge_content_documents(id) ON DELETE CASCADE,
    strategy TEXT NOT NULL CHECK (strategy IN ('rhyme','chunking','comparison','story','association')),
    delay_bucket TEXT NOT NULL CHECK (delay_bucket IN ('same_day','1_3_days','4_7_days','8_plus')),
    result TEXT NOT NULL CHECK (result IN ('remembered','fuzzy','forgot')),
    hints_used BOOLEAN NOT NULL,
    occurred_at TIMESTAMPTZ NOT NULL,
    recorded_at TIMESTAMPTZ NOT NULL,
    fingerprint TEXT NOT NULL,
    tenant_id TEXT NOT NULL DEFAULT 'default',
    PRIMARY KEY (user_id,id)
);
CREATE INDEX learning_mnemonic_recalls_retention ON learning_mnemonic_recalls(recorded_at);
CREATE INDEX learning_mnemonic_recalls_content ON learning_mnemonic_recalls(content_id);

CREATE FUNCTION erase_optional_mnemonic_recalls() RETURNS trigger AS $$
BEGIN
    IF NOT NEW.enabled OR NEW.mnemonic_recall_policy_version <> 'mnemonic-recall-v1' THEN
        DELETE FROM learning_mnemonic_recalls WHERE user_id=NEW.user_id;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;
CREATE TRIGGER mnemonic_recall_consent AFTER UPDATE OF enabled,mnemonic_recall_policy_version
    ON learning_analytics_preferences FOR EACH ROW EXECUTE FUNCTION erase_optional_mnemonic_recalls();
