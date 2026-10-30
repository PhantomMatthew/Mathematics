DROP TRIGGER IF EXISTS learning_ai_account_deleted ON users;
DROP FUNCTION IF EXISTS delete_learning_ai_on_account_delete();
DROP TRIGGER IF EXISTS learning_ai_attempt_independence ON mistake_attempts;
DROP TRIGGER IF EXISTS learning_ai_work_independence ON priority_learning_documents;
DROP FUNCTION IF EXISTS guard_learning_ai_independence();
DROP TABLE IF EXISTS learning_ai_assistance;
DROP TABLE IF EXISTS learning_ai_requests;
DROP TABLE IF EXISTS learning_assessments;
DROP TABLE IF EXISTS learning_tutor_sessions;
