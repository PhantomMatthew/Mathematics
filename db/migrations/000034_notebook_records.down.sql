DROP TABLE IF EXISTS notebook_merges;
DROP TABLE IF EXISTS notebook_mistakes;
DROP TABLE IF EXISTS notebooks;
DROP TABLE IF EXISTS mistake_attempts;
DROP TRIGGER IF EXISTS trg_notebook_capture_original ON mistakes;
DROP FUNCTION IF EXISTS capture_notebook_original();
DROP TABLE IF EXISTS mistake_learning_records;
DROP FUNCTION IF EXISTS protect_notebook_original();
