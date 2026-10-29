CREATE TABLE priority_learning_documents (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('paper','work','check','material')),
    payload JSONB NOT NULL CHECK (jsonb_typeof(payload) = 'object'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_priority_documents_owner_kind ON priority_learning_documents(user_id,kind,id);
CREATE TRIGGER trg_priority_documents_touch BEFORE UPDATE ON priority_learning_documents
    FOR EACH ROW EXECUTE FUNCTION touch_updated_at();
