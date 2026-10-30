CREATE TABLE learning_coordination (
    id UUID PRIMARY KEY,
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('proposal','companion','share','teacher_feedback','teacher_dispute')),
    actor_id UUID REFERENCES users(id) ON DELETE SET NULL,
    work_id UUID REFERENCES priority_learning_documents(id) ON DELETE CASCADE,
    class_id UUID REFERENCES classes(id) ON DELETE SET NULL,
    teacher_id UUID REFERENCES users(id) ON DELETE SET NULL,
    payload JSONB NOT NULL CHECK (jsonb_typeof(payload)='object' AND octet_length(payload::text)<=262144),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX learning_coordination_owner ON learning_coordination(user_id,kind,id);
CREATE INDEX learning_coordination_teacher ON learning_coordination(teacher_id,kind,id);
CREATE INDEX learning_coordination_work ON learning_coordination(work_id);
CREATE TRIGGER learning_coordination_touch BEFORE UPDATE ON learning_coordination
    FOR EACH ROW EXECUTE FUNCTION touch_updated_at();

-- Portable audit copies are inert: restore never recreates a live grant or a
-- claim that a parent/teacher identity was authenticated by the importing user.
CREATE TABLE learning_coordination_archives (
    user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    id UUID NOT NULL,
    snapshot JSONB NOT NULL CHECK (jsonb_typeof(snapshot)='object' AND octet_length(snapshot::text)<=524288),
    PRIMARY KEY (user_id,id)
);

ALTER TABLE notebook_study_plans ADD COLUMN create_request JSONB;
UPDATE notebook_study_plans SET create_request=payload->'request';
