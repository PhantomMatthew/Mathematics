DELETE FROM learning_ai_requests WHERE purpose='learning_mnemonic_v1';

ALTER TABLE learning_ai_requests
    DROP CONSTRAINT learning_ai_requests_purpose_check,
    ADD CONSTRAINT learning_ai_requests_purpose_check
        CHECK (purpose IN ('learning_tutor_v1','learning_assessment_v1'));
