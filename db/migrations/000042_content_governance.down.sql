DROP TABLE IF EXISTS knowledge_content_issues;
DROP TABLE IF EXISTS knowledge_content_events;
DROP TABLE IF EXISTS knowledge_content_revisions;
DROP TABLE IF EXISTS knowledge_content_documents;
DROP TRIGGER IF EXISTS knowledge_content_author_deleted ON users;
DROP FUNCTION IF EXISTS withdraw_deleted_author_content();
