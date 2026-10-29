DELETE FROM prompt_templates WHERE id = 'subject_variant' AND version = 1;
ALTER TABLE generated_problems DROP COLUMN subject_id;
