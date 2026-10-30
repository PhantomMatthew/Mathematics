-- Refuse a lossy downgrade once independent accounts or additional scopes exist.
-- Silently dropping credentials/claim state would reopen parent control.
DO $$ BEGIN
    IF EXISTS (SELECT 1 FROM family_managed_children WHERE claimed_at IS NOT NULL)
       OR EXISTS (SELECT 1 FROM family_learner_credentials)
       OR EXISTS (SELECT 1 FROM family_disputes)
       OR EXISTS (SELECT 1 FROM family_relationships WHERE NOT granted_scopes <@ ARRAY['read_summary','assist_capture','manage_plans']::TEXT[])
       OR EXISTS (SELECT 1 FROM family_invitations WHERE NOT requested_scopes <@ ARRAY['read_summary','assist_capture','manage_plans']::TEXT[])
       OR EXISTS (SELECT 1 FROM family_actions WHERE action NOT IN ('read_summary','assist_capture','manage_plans'))
    THEN RAISE EXCEPTION 'family account downgrade would discard credentials, claims, disputes or scopes';
    END IF;
END $$;
DROP TABLE family_disputes;
DROP TABLE family_handoffs;
DROP TABLE family_learner_credentials;
ALTER TABLE family_managed_children DROP COLUMN claimed_at;
ALTER TABLE family_relationships DROP CONSTRAINT family_relationships_granted_scopes_check;
ALTER TABLE family_relationships ADD CONSTRAINT family_relationships_granted_scopes_check
    CHECK (granted_scopes <@ ARRAY['read_summary','assist_capture','manage_plans']::TEXT[]);
ALTER TABLE family_actions DROP CONSTRAINT family_actions_action_check;
ALTER TABLE family_actions ADD CONSTRAINT family_actions_action_check
    CHECK (action IN ('read_summary','assist_capture','manage_plans'));
