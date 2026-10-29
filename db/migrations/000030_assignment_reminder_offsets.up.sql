-- 000030: org-svc 作业提醒增强：① 每个作业可配置多个「截止前 N 小时」提醒偏移；② 教师一键催交的限流记录。

-- ① 偏移（小时，1..168，最多 3 个，空数组 = 不提醒；缺省 24h 与旧行为一致）。
-- reminders_set_at：提醒计划最近一次（创建 / PATCH）生效时刻。兜底扫描只补发「计划生效时尚在未来」的偏移，
-- 避免改期后给已错过的偏移补发过时提醒。存量作业回填为 created_at，保持旧扫描语义。
ALTER TABLE assignments
    ADD COLUMN reminder_offsets_hours SMALLINT[] NOT NULL DEFAULT '{24}'
        CHECK (cardinality(reminder_offsets_hours) <= 3),
    ADD COLUMN reminders_set_at TIMESTAMPTZ NOT NULL DEFAULT now();
UPDATE assignments SET reminders_set_at = created_at;

-- DUE_SOON 去重粒度从 (作业, 学生) 细化为 (作业, 学生, 偏移)；其它 kind 的 offset_hours 恒为 0。
ALTER TABLE assignment_reminders ADD COLUMN offset_hours INT NOT NULL DEFAULT 0;
UPDATE assignment_reminders SET offset_hours = 24 WHERE kind = 'DUE_SOON';
ALTER TABLE assignment_reminders DROP CONSTRAINT assignment_reminders_pkey;
ALTER TABLE assignment_reminders ADD PRIMARY KEY (assignment_id, user_id, kind, offset_hours);

-- ② 一键催交：每个作业一行，last_nudged_at 用于「同一作业 N 小时内最多 1 次」的原子限流，
-- nudge_count 参与 outbox 事件 ID，使不同次催交的事件互不去重。只存计数与时间，不含任何学生信息。
CREATE TABLE assignment_nudges (
    assignment_id  UUID PRIMARY KEY REFERENCES assignments(id) ON DELETE CASCADE,
    last_nudged_at TIMESTAMPTZ NOT NULL,
    nudge_count    INT NOT NULL DEFAULT 1,
    tenant_id      TEXT NOT NULL DEFAULT 'default'
);
