DROP INDEX IF EXISTS idx_assignments_due;
ALTER TABLE assignments DROP COLUMN IF EXISTS withdrawn_at;
DROP TABLE IF EXISTS assignment_reminders;
DROP TABLE IF EXISTS class_stats_snapshots;
DROP INDEX IF EXISTS idx_class_departures_left_at;
DROP TABLE IF EXISTS class_departures;
