-- Explicit business timers are independent of optional analytics.
CREATE TABLE learning_session_owners (
    user_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    last_alert_at TIMESTAMPTZ
);
CREATE TABLE learning_session_ids (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    fingerprint TEXT NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX learning_session_ids_owner ON learning_session_ids(user_id,expires_at);
CREATE INDEX learning_session_ids_expiry ON learning_session_ids(expires_at);
CREATE TABLE learning_sessions (
    id UUID PRIMARY KEY REFERENCES learning_session_ids(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    continuable BOOLEAN NOT NULL,
    state JSONB NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL
);
CREATE UNIQUE INDEX learning_sessions_one_continuable ON learning_sessions(user_id) WHERE continuable;
CREATE INDEX learning_sessions_owner ON learning_sessions(user_id,updated_at DESC);
CREATE INDEX learning_sessions_retention ON learning_sessions(updated_at);
CREATE TABLE learning_session_commands (
    request_id UUID PRIMARY KEY,
    session_id UUID NOT NULL REFERENCES learning_sessions(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    fingerprint TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL
);
CREATE INDEX learning_session_commands_owner ON learning_session_commands(user_id,created_at);
CREATE INDEX learning_session_commands_retention ON learning_session_commands(created_at);

CREATE FUNCTION erase_account_learning_sessions() RETURNS trigger AS $$
BEGIN
    IF NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL THEN
        UPDATE learning_session_ids SET expires_at=clock_timestamp()+interval '7 days' WHERE user_id=NEW.id
            AND id IN (SELECT id FROM learning_sessions WHERE user_id=NEW.id);
        DELETE FROM learning_sessions WHERE user_id=NEW.id;
        DELETE FROM learning_session_owners WHERE user_id=NEW.id;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;
CREATE TRIGGER learning_session_account_delete AFTER UPDATE OF deleted_at ON users
    FOR EACH ROW EXECUTE FUNCTION erase_account_learning_sessions();
