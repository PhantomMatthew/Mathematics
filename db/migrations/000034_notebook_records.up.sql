-- Notebook metadata is online-only; existing mistake/review entities retain their sync protocol.
CREATE TABLE mistake_learning_records (
    mistake_id UUID PRIMARY KEY REFERENCES mistakes(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id),
    original_content JSONB NOT NULL CHECK (jsonb_typeof(original_content) = 'object'),
    dossier JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(dossier) = 'object'),
    provenance TEXT NOT NULL DEFAULT 'captured_at_insert'
        CHECK (provenance IN ('captured_at_insert', 'migration_snapshot', 'backup')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_learning_records_owner ON mistake_learning_records(user_id, mistake_id);

INSERT INTO mistake_learning_records(mistake_id,user_id,original_content,dossier,provenance)
SELECT id,user_id,content,jsonb_build_object('original_answer',coalesce(content->>'my_answer','')),
       'migration_snapshot' FROM mistakes;

CREATE FUNCTION capture_notebook_original() RETURNS trigger AS $$
BEGIN
    INSERT INTO mistake_learning_records(mistake_id,user_id,original_content,dossier)
    VALUES (NEW.id,NEW.user_id,NEW.content,
            jsonb_build_object('original_answer',coalesce(NEW.content->>'my_answer','')))
    ON CONFLICT (mistake_id) DO NOTHING;
    RETURN NEW;
END $$ LANGUAGE plpgsql;
CREATE TRIGGER trg_notebook_capture_original AFTER INSERT OR UPDATE OF content ON mistakes
    FOR EACH ROW EXECUTE FUNCTION capture_notebook_original();

CREATE FUNCTION protect_notebook_original() RETURNS trigger AS $$
BEGIN
    IF NEW.mistake_id <> OLD.mistake_id OR NEW.user_id <> OLD.user_id
       OR NEW.original_content IS DISTINCT FROM OLD.original_content
       OR NEW.provenance <> OLD.provenance
       OR NEW.dossier->'original_answer' IS DISTINCT FROM OLD.dossier->'original_answer' THEN
        RAISE EXCEPTION 'original notebook capture is immutable' USING ERRCODE = '23514';
    END IF;
    NEW.updated_at = now();
    RETURN NEW;
END $$ LANGUAGE plpgsql;
CREATE TRIGGER trg_notebook_original_immutable BEFORE UPDATE ON mistake_learning_records
    FOR EACH ROW EXECUTE FUNCTION protect_notebook_original();

CREATE TABLE mistake_attempts (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES users(id),
    mistake_id UUID NOT NULL REFERENCES mistakes(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('redo','correction')),
    answer TEXT NOT NULL DEFAULT '' CHECK (length(answer) <= 20000),
    note TEXT NOT NULL DEFAULT '' CHECK (length(note) <= 20000),
    is_correct BOOLEAN,
    independent BOOLEAN NOT NULL DEFAULT false,
    hints_used BOOLEAN NOT NULL DEFAULT false,
    duration_seconds INTEGER NOT NULL DEFAULT 0 CHECK (duration_seconds BETWEEN 0 AND 86400),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_attempts_notebook ON mistake_attempts(user_id,mistake_id,created_at,id);

CREATE TABLE notebooks (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES users(id),
    name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 100),
    kind TEXT NOT NULL CHECK (kind IN ('manual','smart')),
    filters JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(filters) = 'object'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    deleted_at TIMESTAMPTZ
);
CREATE INDEX idx_notebooks_owner ON notebooks(user_id,id) WHERE deleted_at IS NULL;
CREATE TRIGGER trg_notebooks_touch BEFORE UPDATE ON notebooks
    FOR EACH ROW EXECUTE FUNCTION touch_updated_at();
CREATE TABLE notebook_mistakes (
    notebook_id UUID NOT NULL REFERENCES notebooks(id) ON DELETE CASCADE,
    mistake_id UUID NOT NULL REFERENCES mistakes(id) ON DELETE CASCADE,
    PRIMARY KEY (notebook_id,mistake_id)
);
CREATE INDEX idx_notebook_mistakes_reverse ON notebook_mistakes(mistake_id,notebook_id);

-- Keep the source, its original record, attempts and review plans/logs intact.
-- Histories are exposed through this lineage; only the source is archived.
CREATE TABLE notebook_merges (
    source_id UUID PRIMARY KEY REFERENCES mistakes(id) ON DELETE CASCADE,
    target_id UUID NOT NULL REFERENCES mistakes(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES users(id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (source_id <> target_id)
);
CREATE INDEX idx_notebook_merges_target ON notebook_merges(user_id,target_id);
