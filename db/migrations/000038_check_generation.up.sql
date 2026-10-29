ALTER TABLE practice_sets
    ADD COLUMN check_request_id UUID,
    ADD COLUMN check_request_payload JSONB,
    ADD COLUMN first_opened_at TIMESTAMPTZ,
    ADD CONSTRAINT practice_sets_check_request_unique UNIQUE(user_id,check_request_id),
    ADD CONSTRAINT practice_sets_check_request_payload_valid CHECK (
        (check_request_id IS NULL AND check_request_payload IS NULL) OR
        (check_request_id IS NOT NULL AND check_request_payload IS NOT NULL
         AND jsonb_typeof(check_request_payload) = 'object'
         AND octet_length(check_request_payload::text) <= 4096)
    );
