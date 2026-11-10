-- 000050: 内容平台化——内容治理从"知识点讲义"扩展为多内容类型（lesson / problem / paper）。
-- lesson 仍必须挂知识点；problem / paper 以 subject_id 归属学科。修订 payload 上限放宽到 256KB，
-- 各类型的实际上限由 knowledge-svc 校验（lesson 64KB / problem 200KB / paper 64KB）。
-- published_* 为已发布修订的检索索引，在发布、回滚、撤回的同一事务内重建。
ALTER TABLE knowledge_content_documents
    ADD COLUMN kind TEXT NOT NULL DEFAULT 'lesson' CHECK (kind IN ('lesson','problem','paper')),
    ALTER COLUMN kp_id DROP NOT NULL,
    ADD COLUMN subject_id SMALLINT REFERENCES subjects(id),
    ADD COLUMN origin TEXT NOT NULL DEFAULT 'user_contribution'
        CHECK (origin IN ('user_contribution','operator_import')),
    ADD CONSTRAINT knowledge_content_documents_lesson_kp CHECK (kind <> 'lesson' OR kp_id IS NOT NULL),
    ADD CONSTRAINT knowledge_content_documents_subject CHECK (kind = 'lesson' OR subject_id IS NOT NULL);
CREATE INDEX knowledge_content_kind_subject ON knowledge_content_documents(kind, subject_id)
    WHERE published_revision IS NOT NULL;

ALTER TABLE knowledge_content_revisions
    DROP CONSTRAINT knowledge_content_revisions_payload_check,
    ADD CONSTRAINT knowledge_content_revisions_payload_check
        CHECK (jsonb_typeof(payload) = 'object' AND octet_length(payload::text) <= 262144);

CREATE TABLE knowledge_content_published_meta (
    content_id        UUID PRIMARY KEY REFERENCES knowledge_content_documents(id) ON DELETE CASCADE,
    kind              TEXT     NOT NULL CHECK (kind IN ('lesson','problem','paper')),
    subject_id        SMALLINT NOT NULL REFERENCES subjects(id),
    track_id          SMALLINT REFERENCES competition_tracks(id),
    competition_level VARCHAR(30),
    year              SMALLINT,
    stages            TEXT[]   NOT NULL DEFAULT '{}'
                      CHECK (stages <@ ARRAY['primary','junior','senior']::TEXT[]),
    contest_tag_id    INTEGER  REFERENCES competition_tags(id),
    title             VARCHAR(160) NOT NULL DEFAULT '',
    total_score       REAL,
    tenant_id         TEXT     NOT NULL DEFAULT 'default'
);
CREATE INDEX knowledge_content_published_meta_stages ON knowledge_content_published_meta USING GIN(stages);
CREATE INDEX knowledge_content_published_meta_filter
    ON knowledge_content_published_meta(kind, subject_id, track_id, year);

CREATE TABLE knowledge_content_published_kps (
    content_id UUID   NOT NULL REFERENCES knowledge_content_documents(id) ON DELETE CASCADE,
    kp_id      BIGINT NOT NULL REFERENCES knowledge_points(id),
    tenant_id  TEXT   NOT NULL DEFAULT 'default',
    PRIMARY KEY (content_id, kp_id)
);
CREATE INDEX knowledge_content_published_kps_kp ON knowledge_content_published_kps(kp_id);

CREATE TABLE knowledge_content_published_tags (
    content_id UUID    NOT NULL REFERENCES knowledge_content_documents(id) ON DELETE CASCADE,
    tag_id     INTEGER NOT NULL REFERENCES competition_tags(id),
    tenant_id  TEXT    NOT NULL DEFAULT 'default',
    PRIMARY KEY (content_id, tag_id)
);
CREATE INDEX knowledge_content_published_tags_tag ON knowledge_content_published_tags(tag_id);

CREATE TABLE knowledge_content_published_images (
    content_id UUID NOT NULL REFERENCES knowledge_content_documents(id) ON DELETE CASCADE,
    object_key TEXT NOT NULL CHECK (length(object_key) BETWEEN 1 AND 512),
    tenant_id  TEXT NOT NULL DEFAULT 'default',
    PRIMARY KEY (content_id, object_key)
);
CREATE INDEX knowledge_content_published_images_key ON knowledge_content_published_images(object_key);

-- 标签提议的审核决定：只记录，不改写修订内容。
CREATE TABLE knowledge_content_tag_resolutions (
    content_id   UUID        NOT NULL,
    revision     INTEGER     NOT NULL,
    proposal_key VARCHAR(40) NOT NULL,
    decision     TEXT        NOT NULL CHECK (decision IN ('accept','merge','reject')),
    tag_id       INTEGER     REFERENCES competition_tags(id),
    resolver_id  UUID        REFERENCES users(id) ON DELETE SET NULL,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    tenant_id    TEXT        NOT NULL DEFAULT 'default',
    PRIMARY KEY (content_id, revision, proposal_key),
    FOREIGN KEY (content_id, revision)
        REFERENCES knowledge_content_revisions(content_id, revision) ON DELETE CASCADE,
    CHECK ((decision = 'reject' AND tag_id IS NULL) OR (decision <> 'reject' AND tag_id IS NOT NULL))
);

-- 审核资格：非空的 kind / subject_id / track_id / stage 均须与内容匹配；授予与撤销仅限
-- KNOWLEDGE_CONTENT_REVIEWER_IDS 中的管理员。
CREATE TABLE content_reviewer_grants (
    id            UUID PRIMARY KEY,
    user_id       UUID     NOT NULL REFERENCES users(id),
    kind          TEXT     CHECK (kind IS NULL OR kind IN ('lesson','problem','paper')),
    subject_id    SMALLINT REFERENCES subjects(id),
    track_id      SMALLINT REFERENCES competition_tracks(id),
    stage         TEXT     CHECK (stage IS NULL OR stage IN ('primary','junior','senior')),
    evidence_note TEXT     NOT NULL CHECK (length(evidence_note) BETWEEN 1 AND 2000),
    granted_by    UUID     NOT NULL REFERENCES users(id),
    granted_at    TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    revoked_at    TIMESTAMPTZ,
    revoked_by    UUID     REFERENCES users(id),
    revoke_reason TEXT     NOT NULL DEFAULT '' CHECK (length(revoke_reason) <= 2000),
    tenant_id     TEXT     NOT NULL DEFAULT 'default',
    CHECK ((revoked_at IS NULL AND revoked_by IS NULL) OR (revoked_at IS NOT NULL AND revoked_by IS NOT NULL))
);
CREATE INDEX content_reviewer_grants_active ON content_reviewer_grants(user_id) WHERE revoked_at IS NULL;

CREATE OR REPLACE FUNCTION withdraw_deleted_author_content() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO knowledge_content_events(content_id,revision,actor_id,action,note)
        SELECT id,current_revision,NEW.id,'withdraw','account_deleted'
        FROM knowledge_content_documents WHERE author_id=NEW.id AND published_revision IS NOT NULL;
    DELETE FROM knowledge_content_published_meta
        WHERE content_id IN (SELECT id FROM knowledge_content_documents WHERE author_id=NEW.id);
    DELETE FROM knowledge_content_published_kps
        WHERE content_id IN (SELECT id FROM knowledge_content_documents WHERE author_id=NEW.id);
    DELETE FROM knowledge_content_published_tags
        WHERE content_id IN (SELECT id FROM knowledge_content_documents WHERE author_id=NEW.id);
    DELETE FROM knowledge_content_published_images
        WHERE content_id IN (SELECT id FROM knowledge_content_documents WHERE author_id=NEW.id);
    UPDATE knowledge_content_documents
        SET published_revision=NULL,updated_at=clock_timestamp()
        WHERE author_id=NEW.id AND published_revision IS NOT NULL;
    RETURN NEW;
END;
$$;
