ALTER TABLE curricula
    ADD COLUMN metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    ADD CONSTRAINT curricula_metadata_object CHECK (jsonb_typeof(metadata) = 'object');
