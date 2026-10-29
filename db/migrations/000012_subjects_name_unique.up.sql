-- 000012: subjects.name 唯一约束
-- 背景：seedctl resolveSubjects 按学科名解析 id（种子数据按名对齐），
-- 名字不唯一则解析歧义；同时为 --create-subject 的 ON CONFLICT 提供约束基础。

ALTER TABLE subjects ADD CONSTRAINT subjects_name_key UNIQUE (name);
