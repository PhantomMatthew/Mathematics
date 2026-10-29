-- 000004_prompt_template_seed.up.sql
-- 变式生成模板 v1（ARCHITECTURE.md §9.3；内容为 Go text/template 语法）
INSERT INTO prompt_templates (id, version, subject_id, gen_type, content, schema, enabled)
VALUES (
    'math_variant',
    1,
    1,
    'VARIANT',
    $tmpl$你是一位资深数学教师。基于给定的错题，生成 {{.N}} 道变式题。

要求：
- 考查与原题完全相同的知识点：{{.KpPath}}
- 改变数值和情境，保持题型与难度一致
- 必须给出完整解答过程和最终答案
- 数值计算必须逐步验证，确保答案正确
- 只输出 JSON，格式：{"variants": [{"stem": "...", "options": [{"key":"A","text":"..."}], "answer": "...", "solution": "..."}]}
  非选择题省略 options 字段

原题：
{{.Stem}}

原题解答：
{{.Solution}}$tmpl$,
    '{"type":"object","required":["variants"]}'::jsonb,
    true
);
