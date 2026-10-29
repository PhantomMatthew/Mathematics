-- 000025: org-svc 账号注销可逆化 + 孤儿组织处理。
-- user.deleted → 成员关系/作业行「挂起」（suspended_at，对一切读写不可见、可恢复）；
-- user.restored（冷静期内恢复账号）→ 解除挂起；冷静期届满后 sweeper 才物理清除/匿名化。
-- 唯一 ORG_ADMIN 注销：晋升任期最长的 TEACHER；无教师则归档组织及其班级（可逆，见 archive_reason）。

ALTER TABLE org_members
    ADD COLUMN suspended_at TIMESTAMPTZ,
    -- 挂起时若已晋升继任者，恢复后按该角色回归（TEACHER），避免出现两个互不知情的"原管理员"
    ADD COLUMN restore_role TEXT CHECK (restore_role IN ('ORG_ADMIN', 'TEACHER', 'STUDENT'));

ALTER TABLE class_members ADD COLUMN suspended_at TIMESTAMPTZ;
ALTER TABLE assignment_students ADD COLUMN suspended_at TIMESTAMPTZ;

-- 组织级归档：只读；archive_reason='NO_ADMIN' 表示因无管理员被动归档（恢复管理员时可逆）
ALTER TABLE orgs
    ADD COLUMN archived_at TIMESTAMPTZ,
    ADD COLUMN archive_reason TEXT;

-- classes.archive_reason='ORG_NO_ADMIN' 标记随组织被动归档的班级，恢复时只还原这些
ALTER TABLE classes ADD COLUMN archive_reason TEXT;

CREATE INDEX idx_org_members_suspended ON org_members(user_id) WHERE suspended_at IS NOT NULL;
CREATE INDEX idx_class_members_suspended ON class_members(user_id) WHERE suspended_at IS NOT NULL;
