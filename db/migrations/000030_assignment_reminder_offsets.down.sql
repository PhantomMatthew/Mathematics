DROP TABLE IF EXISTS assignment_nudges;

-- 回到 (作业, 学生, kind) 唯一：DUE_SOON 只保留 24h 偏移那条，其余偏移记录丢弃。
DELETE FROM assignment_reminders WHERE kind = 'DUE_SOON' AND offset_hours <> 24;
ALTER TABLE assignment_reminders DROP CONSTRAINT assignment_reminders_pkey;
ALTER TABLE assignment_reminders DROP COLUMN IF EXISTS offset_hours;
ALTER TABLE assignment_reminders ADD PRIMARY KEY (assignment_id, user_id, kind);

ALTER TABLE assignments DROP COLUMN IF EXISTS reminders_set_at;
ALTER TABLE assignments DROP COLUMN IF EXISTS reminder_offsets_hours;
