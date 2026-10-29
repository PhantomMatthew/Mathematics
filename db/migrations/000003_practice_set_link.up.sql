-- 000003_practice_set_link.up.sql
-- 生成任务与套卷关联：创建套卷时每道错题产生一个生成任务，
-- 套卷 READY 判定 = 其下全部任务 DONE/FAILED（practice-svc 管线）
ALTER TABLE generation_tasks
    ADD COLUMN practice_set_id UUID REFERENCES practice_sets(id) ON DELETE CASCADE;

CREATE INDEX idx_gen_tasks_set ON generation_tasks(practice_set_id);

-- 生成重试上限（交叉验证不一致时的重生成次数，§9.3 最多 2 次）
ALTER TABLE generation_tasks ADD COLUMN retry_count INT NOT NULL DEFAULT 0;
