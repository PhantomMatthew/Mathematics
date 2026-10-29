ALTER TABLE generated_problems ADD COLUMN subject_id SMALLINT REFERENCES subjects(id);

-- Historical subject metadata must not manufacture newer synchronization versions.
ALTER TABLE generated_problems DISABLE TRIGGER trg_gen_problems_seq;
UPDATE generated_problems p SET subject_id = m.subject_id
FROM mistakes m WHERE m.id = p.mistake_id;
ALTER TABLE generated_problems ENABLE TRIGGER trg_gen_problems_seq;

INSERT INTO prompt_templates (id, version, subject_id, gen_type, content, schema, enabled)
VALUES (
    'subject_variant', 1, NULL, 'VARIANT',
    $tmpl$基于给定的{{.SubjectName}}错题，生成 {{.N}} 道变式题。

要求：
- 考查与原题相同的知识点：{{.KpPath}}
- 保持题型、学习目标与难度一致，不能简单复述原题
- 遵守本学科的术语、符号与表达规范
- 给出完整解答、最终答案；生成后独立核查题干条件与答案
- 只输出 JSON：{"variants": [{"stem": "...", "options": [{"key":"A","text":"..."}], "answer": "...", "solution": "..."}]}
  非选择题省略 options 字段

原题：
{{.Stem}}

原题解答：
{{.Solution}}$tmpl$,
    '{"type":"object","required":["variants"]}'::jsonb,
    true
);
