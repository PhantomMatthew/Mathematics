-- Optional assisted learning is deliberately separate from attempts/mastery.
CREATE TABLE learning_tutor_sessions (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    payload JSONB NOT NULL CHECK (jsonb_typeof(payload)='object' AND octet_length(payload::text)<=1048576),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()+INTERVAL '90 days'
);
CREATE INDEX learning_tutor_owner ON learning_tutor_sessions(user_id,created_at DESC);
CREATE INDEX learning_tutor_expiry ON learning_tutor_sessions(expires_at);

CREATE TABLE learning_assessments (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    payload JSONB NOT NULL CHECK (jsonb_typeof(payload)='object' AND octet_length(payload::text)<=2097152),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()+INTERVAL '90 days'
);
CREATE INDEX learning_assessment_owner ON learning_assessments(user_id,created_at DESC);
CREATE INDEX learning_assessment_expiry ON learning_assessments(expires_at);

-- This ledger commits BEFORE the external request. Unknown outcomes never
-- automatically resend a stable request ID, even if the notebook tx rolls back.
CREATE TABLE learning_ai_requests (
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    request_id UUID NOT NULL,
    entity_id UUID NOT NULL,
    purpose TEXT NOT NULL CHECK (purpose IN ('learning_tutor_v1','learning_assessment_v1')),
    input_hash TEXT NOT NULL CHECK (length(input_hash)=64),
    state TEXT NOT NULL CHECK (state IN ('pending','complete','failed')),
    response JSONB CHECK (response IS NULL OR (jsonb_typeof(response)='object' AND octet_length(response::text)<=131072)),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()+INTERVAL '90 days',
    PRIMARY KEY (user_id,request_id),
    CHECK ((state='complete')=(response IS NOT NULL))
);
CREATE INDEX learning_ai_request_quota ON learning_ai_requests(user_id,created_at);
CREATE INDEX learning_ai_request_expiry ON learning_ai_requests(expires_at);

-- Content-free markers outlive deletion of a chat so deleting a conversation
-- does not turn its associated source response into "independent" evidence.
CREATE TABLE learning_ai_assistance (
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    source_kind TEXT NOT NULL CHECK (source_kind IN ('mistake','work','paper','lesson')),
    source_id UUID NOT NULL,
    question_id TEXT NOT NULL DEFAULT '',
    related_mistake_id UUID,
    last_assisted_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()+INTERVAL '90 days',
    PRIMARY KEY (user_id,source_kind,source_id,question_id)
);
CREATE INDEX learning_ai_assistance_expiry ON learning_ai_assistance(expires_at);
CREATE INDEX learning_ai_assistance_mistake ON learning_ai_assistance(user_id,related_mistake_id);

CREATE FUNCTION guard_learning_ai_independence() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP='INSERT' AND TG_TABLE_NAME='mistake_attempts' THEN
        -- BEFORE INSERT runs even for ON CONFLICT DO NOTHING. Exact retries
        -- of genuine pre-assistance history remain idempotent.
        IF EXISTS (SELECT 1 FROM mistake_attempts a WHERE a.id=NEW.id AND a.user_id=NEW.user_id
            AND (to_jsonb(a)-'created_at')=(to_jsonb(NEW)-'created_at')) THEN
            RETURN NEW;
        END IF;
    END IF;
    -- Preserve honestly recorded pre-assistance history when only feedback or
    -- review-request metadata changes. Editing the actual response is checked.
    IF TG_OP='UPDATE' THEN
        IF TG_TABLE_NAME='mistake_attempts' THEN
            IF to_jsonb(NEW)=to_jsonb(OLD) THEN
                RETURN NEW;
            END IF;
        ELSIF NEW.kind='work' AND OLD.kind='work'
            AND NEW.user_id=OLD.user_id AND NEW.id=OLD.id
            AND (NEW.payload-'feedback'-'review_requests')=(OLD.payload-'feedback'-'review_requests') THEN
            RETURN NEW;
        END IF;
    END IF;
    IF TG_TABLE_NAME='mistake_attempts' THEN
        IF NEW.independent AND EXISTS (
            SELECT 1 FROM learning_ai_assistance a WHERE a.user_id=NEW.user_id
            AND a.expires_at>clock_timestamp() AND
            ((a.source_kind='mistake' AND a.source_id=NEW.mistake_id) OR a.related_mistake_id=NEW.mistake_id)
        ) THEN
            RAISE EXCEPTION 'AI-assisted source cannot claim independent redo; set independent=false and hints_used=true'
                USING ERRCODE='23514';
        END IF;
    ELSIF NEW.kind='work' AND NEW.payload->>'independent'='true' AND EXISTS (
        SELECT 1 FROM learning_ai_assistance a WHERE a.user_id=NEW.user_id AND a.expires_at>clock_timestamp()
        AND ((a.source_kind='work' AND a.source_id=NEW.id)
            OR (a.source_kind='mistake' AND a.source_id::text=NEW.payload->>'mistake_id')
            OR (a.related_mistake_id::text=NEW.payload->>'mistake_id')
            OR (a.source_kind='paper' AND a.source_id::text=NEW.payload->>'paper_id'
                AND (a.question_id='' OR a.question_id=NEW.payload->>'question_id')))
    ) THEN
        RAISE EXCEPTION 'AI-assisted source cannot claim independent work; set independent=false and hints_used=true'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER learning_ai_attempt_independence BEFORE INSERT OR UPDATE ON mistake_attempts
    FOR EACH ROW EXECUTE FUNCTION guard_learning_ai_independence();
CREATE TRIGGER learning_ai_work_independence BEFORE INSERT OR UPDATE ON priority_learning_documents
    FOR EACH ROW EXECUTE FUNCTION guard_learning_ai_independence();

CREATE FUNCTION delete_learning_ai_on_account_delete() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    DELETE FROM learning_tutor_sessions WHERE user_id=NEW.id;
    DELETE FROM learning_assessments WHERE user_id=NEW.id;
    DELETE FROM learning_ai_requests WHERE user_id=NEW.id;
    DELETE FROM learning_ai_assistance WHERE user_id=NEW.id;
    RETURN NEW;
END;
$$;
CREATE TRIGGER learning_ai_account_deleted AFTER UPDATE OF deleted_at ON users
    FOR EACH ROW WHEN (OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL)
    EXECUTE FUNCTION delete_learning_ai_on_account_delete();
