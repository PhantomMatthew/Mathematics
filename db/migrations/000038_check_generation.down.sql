ALTER TABLE practice_sets
    DROP CONSTRAINT IF EXISTS practice_sets_check_request_payload_valid,
    DROP CONSTRAINT IF EXISTS practice_sets_check_request_unique,
    DROP COLUMN IF EXISTS first_opened_at,
    DROP COLUMN IF EXISTS check_request_payload,
    DROP COLUMN IF EXISTS check_request_id;
