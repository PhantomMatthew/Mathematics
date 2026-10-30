ALTER TABLE family_learner_credentials
    ADD COLUMN recovery_generated_at TIMESTAMPTZ,
    ADD COLUMN recovery_failed_attempts INTEGER NOT NULL DEFAULT 0 CHECK (recovery_failed_attempts BETWEEN 0 AND 5),
    ADD COLUMN recovery_locked_until TIMESTAMPTZ,
    ADD COLUMN recovery_revoked_before BIGINT NOT NULL DEFAULT 0 CHECK (recovery_revoked_before>=0);

-- A minimal decision tombstone survives detailed-case retention. This only
-- permits a fresh learner consent flow; it never creates/reactivates a grant.
ALTER TABLE family_disputes
    ADD COLUMN new_consent_allowed BOOLEAN NOT NULL DEFAULT false,
    ADD COLUMN details_removed_at TIMESTAMPTZ;
CREATE INDEX family_dispute_retention ON family_disputes(created_at,id) WHERE details_removed_at IS NULL;

CREATE TABLE family_recovery_codes (
    child_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    code_hash BYTEA NOT NULL CHECK (octet_length(code_hash)=32),
    PRIMARY KEY (child_id,code_hash)
);
CREATE TABLE family_recovery_audit (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    child_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    action TEXT NOT NULL CHECK (action IN ('generated','recovered','revoked','failed')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX family_recovery_audit_child ON family_recovery_audit(child_id,id);
CREATE INDEX family_recovery_audit_expiry ON family_recovery_audit(created_at,id);

CREATE TABLE family_adjudication_cases (
    id UUID PRIMARY KEY,
    tenant_id TEXT NOT NULL,
    dispute_id UUID NOT NULL UNIQUE REFERENCES family_disputes(id) ON DELETE CASCADE,
    relationship_id UUID NOT NULL,
    reporter_id UUID NOT NULL,
    parent_id UUID NOT NULL,
    child_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    status TEXT NOT NULL CHECK (status IN ('submitted','accepted','information_requested','decided','appealed')),
    revision INTEGER NOT NULL DEFAULT 1 CHECK (revision BETWEEN 1 AND 100),
    reason TEXT NOT NULL CHECK (char_length(reason) BETWEEN 1 AND 2000),
    external_reference TEXT NOT NULL DEFAULT '' CHECK (external_reference ~ '^[A-Za-z0-9._:-]{0,200}$'),
    decision TEXT NOT NULL DEFAULT '' CHECK (decision IN ('','uphold_restriction','close_no_finding')),
    assigned_operator UUID,
    appeal_count INTEGER NOT NULL DEFAULT 0 CHECK (appeal_count BETWEEN 0 AND 2),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT (clock_timestamp()+interval '365 days')
);
CREATE INDEX family_case_participant ON family_adjudication_cases(tenant_id,child_id,id);
CREATE INDEX family_case_parent ON family_adjudication_cases(tenant_id,parent_id,id);
CREATE INDEX family_case_operator ON family_adjudication_cases(tenant_id,id);
CREATE INDEX family_case_expiry ON family_adjudication_cases(expires_at,id);

-- Append-only through the API. Account purge/retention removes the whole case.
-- Request hashes and original responses make retries stable after later changes.
CREATE TABLE family_case_events (
    case_id UUID NOT NULL REFERENCES family_adjudication_cases(id) ON DELETE CASCADE,
    revision INTEGER NOT NULL CHECK (revision BETWEEN 1 AND 100),
    request_id UUID NOT NULL,
    actor_id UUID NOT NULL,
    action TEXT NOT NULL CHECK (action IN ('create','submit_info','appeal','accept','request_info','decide')),
    request_hash BYTEA NOT NULL CHECK (octet_length(request_hash)=32),
    reason TEXT NOT NULL DEFAULT '' CHECK (char_length(reason)<=2000),
    external_reference TEXT NOT NULL DEFAULT '' CHECK (external_reference ~ '^[A-Za-z0-9._:-]{0,200}$'),
    decision TEXT NOT NULL DEFAULT '' CHECK (decision IN ('','uphold_restriction','close_no_finding')),
    response JSONB NOT NULL CHECK (octet_length(response::text)<=16384),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (case_id,revision),
    UNIQUE (case_id,request_id)
);
