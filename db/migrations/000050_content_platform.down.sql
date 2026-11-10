CREATE OR REPLACE FUNCTION withdraw_deleted_author_content() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO knowledge_content_events(content_id,revision,actor_id,action,note)
        SELECT id,current_revision,NEW.id,'withdraw','account_deleted'
        FROM knowledge_content_documents WHERE author_id=NEW.id AND published_revision IS NOT NULL;
    UPDATE knowledge_content_documents
        SET published_revision=NULL,updated_at=clock_timestamp()
        WHERE author_id=NEW.id AND published_revision IS NOT NULL;
    RETURN NEW;
END;
$$;

DROP TABLE IF EXISTS content_reviewer_grants;
DROP TABLE IF EXISTS knowledge_content_tag_resolutions;
DROP TABLE IF EXISTS knowledge_content_published_images;
DROP TABLE IF EXISTS knowledge_content_published_tags;
DROP TABLE IF EXISTS knowledge_content_published_kps;
DROP TABLE IF EXISTS knowledge_content_published_meta;

-- 题目与试卷在旧结构中无法表示（kp_id NOT NULL），回滚时随修订、事件、反馈级联删除。
DELETE FROM knowledge_content_documents WHERE kind <> 'lesson';

ALTER TABLE knowledge_content_revisions
    DROP CONSTRAINT knowledge_content_revisions_payload_check,
    ADD CONSTRAINT knowledge_content_revisions_payload_check
        CHECK (jsonb_typeof(payload) = 'object' AND octet_length(payload::text) <= 65536);

DROP INDEX IF EXISTS knowledge_content_kind_subject;
ALTER TABLE knowledge_content_documents
    DROP CONSTRAINT IF EXISTS knowledge_content_documents_subject,
    DROP CONSTRAINT IF EXISTS knowledge_content_documents_lesson_kp,
    DROP COLUMN IF EXISTS origin,
    DROP COLUMN IF EXISTS subject_id,
    DROP COLUMN IF EXISTS kind,
    ALTER COLUMN kp_id SET NOT NULL;
