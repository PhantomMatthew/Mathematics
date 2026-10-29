-- 000027: org-svc ① 班级统计防差分（任期门槛 / 退班冷却 / 日快照）；② 作业提醒（推送去重 + 撤回标记）。

-- ① 退班冷却：学生退班/被移出时记一行，冷却期（ORG_REJOIN_COOLDOWN_DAYS）内凭邀请码重新入班返回
-- 409 REJOIN_COOLDOWN。只为冷却而留：过期由 sweeper 清除，账号清除时随之删除。
CREATE TABLE class_departures (
    class_id  UUID NOT NULL REFERENCES classes(id) ON DELETE CASCADE,
    user_id   UUID NOT NULL,
    left_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    tenant_id TEXT NOT NULL DEFAULT 'default',
    PRIMARY KEY (class_id, user_id)
);
CREATE INDEX idx_class_departures_left_at ON class_departures(left_at);

-- ① 日快照：班级统计结果按 (class, window_days, subject) 冻结一天（成员集合在生成时刻定格，
-- 之后入/退班不影响已发布的数字）。payload 是聚合 JSON，不含任何个人标识。
CREATE TABLE class_stats_snapshots (
    class_id    UUID NOT NULL REFERENCES classes(id) ON DELETE CASCADE,
    window_days INT NOT NULL,
    subject_id  SMALLINT NOT NULL DEFAULT 0,
    snapshot_at TIMESTAMPTZ NOT NULL,
    payload     JSONB NOT NULL,
    tenant_id   TEXT NOT NULL DEFAULT 'default',
    PRIMARY KEY (class_id, window_days, subject_id)
);

-- ② 作业提醒去重：(作业, 收件人, 类型) 唯一 = 每类提醒对每人最多发一次（与 outbox 同事务写入）。
-- ASSIGNED / DUE_SOON 收件人是学生；DUE_SUMMARY 收件人是布置作业的教师。
CREATE TABLE assignment_reminders (
    assignment_id UUID NOT NULL REFERENCES assignments(id) ON DELETE CASCADE,
    user_id       UUID NOT NULL,
    kind          TEXT NOT NULL CHECK (kind IN ('ASSIGNED', 'DUE_SOON', 'DUE_SUMMARY')),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    tenant_id     TEXT NOT NULL DEFAULT 'default',
    PRIMARY KEY (assignment_id, user_id, kind)
);

-- ② 撤回的作业：不再产生任何提醒（撤回入口见 WithdrawAssignment）。
ALTER TABLE assignments ADD COLUMN withdrawn_at TIMESTAMPTZ;
CREATE INDEX idx_assignments_due ON assignments(due_at) WHERE due_at IS NOT NULL AND withdrawn_at IS NULL;
