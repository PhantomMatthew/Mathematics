-- Declarations and mutual consent are not legal guardianship/age verification.
-- No users FKs: account purging must not be blocked by family history.
CREATE TABLE family_profiles (
    tenant_id TEXT NOT NULL,
    user_id UUID NOT NULL,
    enabled BOOLEAN NOT NULL DEFAULT true,
    display_name VARCHAR(50) NOT NULL,
    verification TEXT NOT NULL DEFAULT 'self_declared' CHECK (verification = 'self_declared'),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (tenant_id, user_id)
);

-- A managed learner has its own user record and no authentication credentials.
-- Retained after unlinking; only its original creator may explicitly reactivate it.
CREATE TABLE family_managed_children (
    child_id UUID PRIMARY KEY,
    tenant_id TEXT NOT NULL,
    creator_id UUID NOT NULL,
    nickname VARCHAR(50) NOT NULL,
    grade SMALLINT NOT NULL CHECK (grade BETWEEN 1 AND 12),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX family_managed_creator ON family_managed_children(tenant_id,creator_id);

CREATE TABLE family_relationships (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id TEXT NOT NULL,
    parent_id UUID NOT NULL,
    child_id UUID NOT NULL,
    relationship TEXT NOT NULL CHECK (relationship IN ('parent','guardian')),
    managed_child BOOLEAN NOT NULL,
    verification TEXT NOT NULL CHECK (verification IN ('self_declared','mutual_confirmation')),
    granted_scopes TEXT[] NOT NULL CHECK (granted_scopes <@ ARRAY['read_summary','assist_capture','manage_plans']::TEXT[]),
    status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','revoked')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (tenant_id,parent_id,child_id),
    CHECK (parent_id <> child_id)
);
CREATE INDEX family_relationship_child ON family_relationships(tenant_id,child_id,id);
CREATE INDEX family_relationship_parent ON family_relationships(tenant_id,parent_id,id);

CREATE TABLE family_invitations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id TEXT NOT NULL,
    parent_id UUID NOT NULL,
    code_hash TEXT NOT NULL UNIQUE,
    relationship TEXT NOT NULL CHECK (relationship IN ('parent','guardian')),
    requested_scopes TEXT[] NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','accepted','revoked')),
    accepted_by UUID,
    expires_at TIMESTAMPTZ NOT NULL DEFAULT (clock_timestamp() + interval '24 hours'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX family_invitation_owner ON family_invitations(tenant_id,parent_id,id);

CREATE TABLE family_actions (
    id UUID PRIMARY KEY,
    tenant_id TEXT NOT NULL,
    actor_id UUID NOT NULL,
    child_id UUID NOT NULL,
    relationship_id UUID NOT NULL,
    action TEXT NOT NULL CHECK (action IN ('read_summary','assist_capture','manage_plans')),
    payload_hash TEXT NOT NULL CHECK (payload_hash ~ '^[0-9a-f]{64}$'),
    resource_id UUID,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','succeeded','failed')),
    attempt INTEGER NOT NULL DEFAULT 1 CHECK (attempt > 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX family_action_actor ON family_actions(tenant_id,actor_id,id);
CREATE INDEX family_action_child ON family_actions(tenant_id,child_id,id);

CREATE TABLE family_action_attempts (
    action_id UUID NOT NULL REFERENCES family_actions(id) ON DELETE CASCADE,
    attempt INTEGER NOT NULL CHECK (attempt > 0),
    status TEXT NOT NULL CHECK (status IN ('succeeded','failed')),
    resource_id UUID,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (action_id,attempt)
);
