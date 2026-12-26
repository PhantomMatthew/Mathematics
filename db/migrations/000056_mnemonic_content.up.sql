ALTER TABLE knowledge_content_documents
    DROP CONSTRAINT knowledge_content_documents_kind_check,
    DROP CONSTRAINT knowledge_content_documents_lesson_kp,
    DROP CONSTRAINT knowledge_content_documents_subject,
    ADD CONSTRAINT knowledge_content_documents_kind_check CHECK (kind IN ('lesson','problem','paper','mnemonic')),
    ADD CONSTRAINT knowledge_content_documents_lesson_kp CHECK (kind NOT IN ('lesson','mnemonic') OR kp_id IS NOT NULL),
    ADD CONSTRAINT knowledge_content_documents_subject CHECK (kind IN ('lesson','mnemonic') OR subject_id IS NOT NULL);

ALTER TABLE knowledge_content_published_meta
    DROP CONSTRAINT knowledge_content_published_meta_kind_check,
    ADD CONSTRAINT knowledge_content_published_meta_kind_check CHECK (kind IN ('lesson','problem','paper','mnemonic'));

ALTER TABLE content_reviewer_grants
    DROP CONSTRAINT content_reviewer_grants_kind_check,
    ADD CONSTRAINT content_reviewer_grants_kind_check CHECK (kind IS NULL OR kind IN ('lesson','problem','paper','mnemonic'));
