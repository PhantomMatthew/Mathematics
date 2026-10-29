-- ocr_tasks 加 user_id 冗余列：mistake.created 事件写入，worker 不再跨服务子查询 mistakes 取属主。
ALTER TABLE ocr_tasks ADD COLUMN user_id UUID REFERENCES users(id);

-- 存量回填：ocr_tasks.mistake_id 有外键，mistakes 必存在，回填后无 NULL
UPDATE ocr_tasks t SET user_id = m.user_id
FROM mistakes m
WHERE m.id = t.mistake_id;

ALTER TABLE ocr_tasks ALTER COLUMN user_id SET NOT NULL;

CREATE INDEX idx_ocr_tasks_user ON ocr_tasks(user_id);
