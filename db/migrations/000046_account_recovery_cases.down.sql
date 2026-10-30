DROP TABLE IF EXISTS family_case_events;
DROP TABLE IF EXISTS family_adjudication_cases;
DROP TABLE IF EXISTS family_recovery_audit;
DROP TABLE IF EXISTS family_recovery_codes;
ALTER TABLE family_disputes
    DROP COLUMN new_consent_allowed,
    DROP COLUMN details_removed_at;
ALTER TABLE family_learner_credentials
    DROP COLUMN recovery_generated_at,
    DROP COLUMN recovery_failed_attempts,
    DROP COLUMN recovery_locked_until,
    DROP COLUMN recovery_revoked_before;
