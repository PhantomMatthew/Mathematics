-- Optional, owner-only derived analysis. No answers, event stream or backup consent.
CREATE TABLE learning_analytics_preferences (
    user_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    enabled BOOLEAN NOT NULL DEFAULT false,
    revision BIGINT NOT NULL DEFAULT 0 CHECK (revision >= 0),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE learning_analytics_feedback (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES learning_analytics_preferences(user_id) ON DELETE CASCADE,
    recommendation_id TEXT NOT NULL CHECK (length(recommendation_id) BETWEEN 1 AND 100),
    response TEXT NOT NULL CHECK (response IN ('dismiss','correct')),
    note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 500),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX learning_analytics_feedback_owner ON learning_analytics_feedback(user_id,created_at,id);

CREATE FUNCTION erase_optional_learning_analytics() RETURNS trigger AS $$
BEGIN
    IF NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL THEN
        INSERT INTO learning_analytics_preferences(user_id,enabled,revision) VALUES(NEW.id,false,1)
        ON CONFLICT(user_id) DO UPDATE SET enabled=false,
            revision=learning_analytics_preferences.revision+1,updated_at=clock_timestamp();
        DELETE FROM learning_analytics_feedback WHERE user_id=NEW.id;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;
CREATE TRIGGER learning_analytics_account_delete AFTER UPDATE OF deleted_at ON users
    FOR EACH ROW EXECUTE FUNCTION erase_optional_learning_analytics();
