DROP INDEX IF EXISTS idx_class_members_suspended;
DROP INDEX IF EXISTS idx_org_members_suspended;
ALTER TABLE classes DROP COLUMN IF EXISTS archive_reason;
ALTER TABLE orgs DROP COLUMN IF EXISTS archive_reason, DROP COLUMN IF EXISTS archived_at;
ALTER TABLE assignment_students DROP COLUMN IF EXISTS suspended_at;
ALTER TABLE class_members DROP COLUMN IF EXISTS suspended_at;
ALTER TABLE org_members DROP COLUMN IF EXISTS restore_role, DROP COLUMN IF EXISTS suspended_at;
