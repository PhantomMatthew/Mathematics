ALTER TABLE family_relationships DROP CONSTRAINT family_relationships_granted_scopes_check;
ALTER TABLE family_relationships ADD CONSTRAINT family_relationships_granted_scopes_check
    CHECK (granted_scopes <@ ARRAY['read_summary','assist_capture','manage_plans','read_progress','read_feedback','companion_work']::TEXT[]);
ALTER TABLE family_actions DROP CONSTRAINT family_actions_action_check;
ALTER TABLE family_actions ADD CONSTRAINT family_actions_action_check
    CHECK (action IN ('read_summary','assist_capture','manage_plans','read_progress','read_feedback','companion_work'));

-- Explicit, irreversible claim state; absence of refresh sessions is not consent.
ALTER TABLE family_managed_children ADD COLUMN claimed_at TIMESTAMPTZ;

CREATE TABLE family_learner_credentials (
    child_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    tenant_id TEXT NOT NULL,
    creator_id UUID NOT NULL,
    username TEXT NOT NULL UNIQUE CHECK (username ~ '^[a-z0-9][a-z0-9_.-]{5,39}$'),
    password_salt BYTEA NOT NULL CHECK (octet_length(password_salt)=16),
    password_hash BYTEA NOT NULL CHECK (octet_length(password_hash)=32),
    failed_attempts INTEGER NOT NULL DEFAULT 0 CHECK (failed_attempts >= 0),
    locked_until TIMESTAMPTZ,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE family_handoffs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    child_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    creator_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    tenant_id TEXT NOT NULL,
    relationship_id UUID NOT NULL,
    code_hash TEXT NOT NULL UNIQUE CHECK (code_hash ~ '^[0-9a-f]{64}$'),
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','accepted','revoked')),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT (clock_timestamp() + interval '15 minutes'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX family_handoff_child ON family_handoffs(child_id,status);

-- No resolution/verification claim: a dispute records a participant's report only.
CREATE TABLE family_disputes (
    id UUID PRIMARY KEY,
    tenant_id TEXT NOT NULL,
    relationship_id UUID NOT NULL,
    -- Snapshot identities: purging a parent cannot erase the learner's audit.
    -- The learner account owns this history and its physical purge removes it.
    reporter_id UUID NOT NULL,
    parent_id UUID NOT NULL,
    child_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    reason TEXT NOT NULL CHECK (char_length(reason) BETWEEN 1 AND 2000),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX family_dispute_pair ON family_disputes(tenant_id,parent_id,child_id);
