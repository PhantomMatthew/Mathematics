DROP INDEX IF EXISTS idx_attempts_grading_dead;
ALTER TABLE practice_attempts
    DROP COLUMN IF EXISTS grade_retry_count,
    DROP COLUMN IF EXISTS grade_last_error;
