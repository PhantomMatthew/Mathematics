CREATE TABLE knowledge_content_documents (
    id UUID PRIMARY KEY,
    kp_id BIGINT NOT NULL REFERENCES knowledge_points(id) ON DELETE CASCADE,
    author_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    current_revision INTEGER NOT NULL CHECK (current_revision > 0),
    published_revision INTEGER CHECK (published_revision > 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX knowledge_content_kp ON knowledge_content_documents(kp_id);
CREATE INDEX knowledge_content_author ON knowledge_content_documents(author_id);

CREATE TABLE knowledge_content_revisions (
    content_id UUID NOT NULL REFERENCES knowledge_content_documents(id) ON DELETE CASCADE,
    revision INTEGER NOT NULL CHECK (revision > 0),
    status TEXT NOT NULL CHECK (status IN ('draft','in_review','changes_requested','approved','published')),
    payload JSONB NOT NULL CHECK (jsonb_typeof(payload) = 'object' AND octet_length(payload::text) <= 65536),
    reviewer_id UUID REFERENCES users(id) ON DELETE SET NULL,
    reviewed_at TIMESTAMPTZ,
    review_note TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (content_id, revision)
);

CREATE TABLE knowledge_content_events (
    id BIGSERIAL PRIMARY KEY,
    content_id UUID NOT NULL REFERENCES knowledge_content_documents(id) ON DELETE CASCADE,
    revision INTEGER NOT NULL,
    actor_id UUID REFERENCES users(id) ON DELETE SET NULL,
    action TEXT NOT NULL CHECK (action IN ('create','edit','submit','approve','request_changes','publish','rollback','withdraw')),
    note TEXT NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE knowledge_content_issues (
    id UUID PRIMARY KEY,
    author_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kp_id BIGINT REFERENCES knowledge_points(id) ON DELETE CASCADE,
    content_id UUID REFERENCES knowledge_content_documents(id) ON DELETE CASCADE,
    reason TEXT NOT NULL CHECK (length(reason) BETWEEN 1 AND 2000),
    status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','resolved','dismissed')),
    response TEXT NOT NULL DEFAULT '',
    resolver_id UUID REFERENCES users(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    CHECK (kp_id IS NOT NULL OR content_id IS NOT NULL)
);
CREATE INDEX knowledge_content_issues_author ON knowledge_content_issues(author_id);

CREATE FUNCTION withdraw_deleted_author_content() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO knowledge_content_events(content_id,revision,actor_id,action,note)
        SELECT id,current_revision,NEW.id,'withdraw','account_deleted'
        FROM knowledge_content_documents WHERE author_id=NEW.id AND published_revision IS NOT NULL;
    UPDATE knowledge_content_documents
        SET published_revision=NULL,updated_at=clock_timestamp()
        WHERE author_id=NEW.id AND published_revision IS NOT NULL;
    RETURN NEW;
END;
$$;
CREATE TRIGGER knowledge_content_author_deleted AFTER UPDATE OF deleted_at ON users
    FOR EACH ROW WHEN (OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL)
    EXECUTE FUNCTION withdraw_deleted_author_content();
