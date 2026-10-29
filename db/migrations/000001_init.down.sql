-- 000001_init.down.sql
DROP MATERIALIZED VIEW IF EXISTS mv_kp_weakness;
DROP TRIGGER IF EXISTS trg_mistakes_fts ON mistakes;
DROP FUNCTION IF EXISTS mistakes_fts_update;
DROP TRIGGER IF EXISTS trg_plans_touch ON review_plans;
DROP TRIGGER IF EXISTS trg_tags_touch ON tags;
DROP TRIGGER IF EXISTS trg_mistakes_touch ON mistakes;
DROP TRIGGER IF EXISTS trg_users_touch ON users;
DROP FUNCTION IF EXISTS touch_updated_at;

DROP TABLE IF EXISTS llm_usage_logs;
DROP TABLE IF EXISTS prompt_templates;
DROP TABLE IF EXISTS practice_attempts;
DROP TABLE IF EXISTS practice_items;
DROP TABLE IF EXISTS practice_sets;
DROP TABLE IF EXISTS generated_problems;
DROP TABLE IF EXISTS generation_tasks;
DROP TABLE IF EXISTS ocr_tasks;
DROP TABLE IF EXISTS review_logs;
DROP TABLE IF EXISTS review_plans;
DROP TABLE IF EXISTS mistake_tags;
DROP TABLE IF EXISTS mistake_kps;
DROP TABLE IF EXISTS mistakes;
DROP TABLE IF EXISTS tags;
DROP TABLE IF EXISTS knowledge_edges;
DROP TABLE IF EXISTS knowledge_points;
DROP TABLE IF EXISTS subjects;
DROP TABLE IF EXISTS users;

DROP TYPE IF EXISTS kp_edge_type;
DROP TYPE IF EXISTS practice_status;
DROP TYPE IF EXISTS gen_task_status;
DROP TYPE IF EXISTS review_grade;
DROP TYPE IF EXISTS ocr_status;
DROP TYPE IF EXISTS mastery_status;
