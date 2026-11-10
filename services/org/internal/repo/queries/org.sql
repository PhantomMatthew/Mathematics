-- org-svc 查询。跨服务只读表（users / mistakes / mistake_kps / review_plans / review_logs /
-- practice_sets / knowledge_points）仅做聚合或完成度读取，不产生写
-- （数据归属例外同 stats-svc，见 ARCHITECTURE.md §5.1 / §12）。

-- ===================== 组织 =====================

-- name: InsertOrg :one
INSERT INTO orgs (name, org_type, created_by) VALUES ($1, $2, $3) RETURNING *;

-- name: UpsertOrgMember :exec
-- 已有更高/相同角色不降级；STUDENT → TEACHER 升级由 upgrade 参数显式控制。
INSERT INTO org_members (org_id, user_id, role) VALUES (sqlc.arg(org_id), sqlc.arg(user_id), sqlc.arg(role))
ON CONFLICT (org_id, user_id) DO UPDATE
SET role = CASE WHEN sqlc.arg(upgrade)::boolean AND org_members.role = 'STUDENT' THEN EXCLUDED.role ELSE org_members.role END;

-- name: GetOrgForUser :one
SELECT o.id, o.name, o.org_type, o.created_at, (o.archived_at IS NOT NULL)::boolean AS archived, m.role AS my_role
FROM orgs o JOIN org_members m ON m.org_id = o.id AND m.user_id = $2 AND m.suspended_at IS NULL
WHERE o.id = $1 AND o.deleted_at IS NULL;

-- name: ListMyOrgs :many
SELECT o.id, o.name, o.org_type, o.created_at, (o.archived_at IS NOT NULL)::boolean AS archived, m.role AS my_role
FROM orgs o JOIN org_members m ON m.org_id = o.id AND m.suspended_at IS NULL
WHERE m.user_id = $1 AND o.deleted_at IS NULL
ORDER BY o.created_at;

-- name: UpdateOrgName :exec
UPDATE orgs SET name = $2, updated_at = now() WHERE id = $1 AND deleted_at IS NULL;

-- name: ListOrgMembers :many
SELECT m.user_id, coalesce(u.nickname, '')::text AS nickname, m.role, m.joined_at
FROM org_members m JOIN users u ON u.id = m.user_id AND u.deleted_at IS NULL
WHERE m.org_id = $1 AND m.suspended_at IS NULL
ORDER BY m.joined_at;

-- name: GetOrgMemberRole :one
SELECT role FROM org_members WHERE org_id = $1 AND user_id = $2 AND suspended_at IS NULL;

-- name: SetOrgMemberRole :exec
UPDATE org_members SET role = $3 WHERE org_id = $1 AND user_id = $2;

-- name: CountOrgAdmins :one
SELECT count(*)::int FROM org_members m
JOIN users u ON u.id = m.user_id AND u.deleted_at IS NULL
WHERE m.org_id = $1 AND m.role = 'ORG_ADMIN' AND m.suspended_at IS NULL;

-- name: DeleteOrgMember :exec
DELETE FROM org_members WHERE org_id = $1 AND user_id = $2;

-- name: DeleteClassMembersInOrg :exec
DELETE FROM class_members WHERE org_id = $1 AND user_id = $2;

-- name: AnonymizeAssignmentsInOrg :exec
UPDATE assignment_students s
SET user_id = NULL, practice_set_id = NULL, anonymized_at = now(), updated_at = now()
FROM assignments a
WHERE a.id = s.assignment_id AND a.org_id = $1 AND s.user_id = $2;

-- ===================== 班级 =====================

-- name: InsertClass :one
INSERT INTO classes (org_id, name, grade, subject_id, created_by)
VALUES (sqlc.arg(org_id), sqlc.arg(name), sqlc.narg(grade), sqlc.narg(subject_id), sqlc.arg(created_by)) RETURNING *;

-- name: InsertClassMember :exec
INSERT INTO class_members (class_id, org_id, user_id, role, stats_consent_at, invite_id)
VALUES (sqlc.arg(class_id), sqlc.arg(org_id), sqlc.arg(user_id), sqlc.arg(role), sqlc.narg(stats_consent_at), sqlc.narg(invite_id));

-- name: GetClassCtx :one
-- 班级 + 调用者的组织/班级角色；两者皆空 = 非成员（handler 回 NOT_FOUND）。
SELECT c.id, c.org_id, c.name, c.grade, c.subject_id, c.allow_mistake_detail, c.created_at, c.archived_at,
       o.name AS org_name,
       coalesce(om.role, '')::text AS org_role,
       coalesce(cm.role, '')::text AS class_role,
       coalesce(cm.share_mistake_detail, false)::boolean AS my_share_mistake_detail,
       cm.stats_consent_at AS my_stats_consent_at
FROM classes c
JOIN orgs o ON o.id = c.org_id AND o.deleted_at IS NULL
LEFT JOIN org_members om ON om.org_id = c.org_id AND om.user_id = $2 AND om.suspended_at IS NULL
LEFT JOIN class_members cm ON cm.class_id = c.id AND cm.user_id = $2 AND cm.suspended_at IS NULL
WHERE c.id = $1;

-- name: ListClassesByOrg :many
-- 带人数的班级列表；$3=true 时 ORG_ADMIN 视角（全部班级），否则仅本人所在班级。
SELECT c.id, c.org_id, c.name, c.grade, c.subject_id, c.allow_mistake_detail, c.created_at, c.archived_at,
       o.name AS org_name,
       coalesce(cm.role, '')::text AS class_role,
       coalesce(cm.share_mistake_detail, false)::boolean AS my_share_mistake_detail,
       cm.stats_consent_at AS my_stats_consent_at,
       (SELECT count(*) FROM class_members x JOIN users u ON u.id = x.user_id AND u.deleted_at IS NULL
         WHERE x.class_id = c.id AND x.role = 'STUDENT' AND x.suspended_at IS NULL)::int AS student_count,
       (SELECT count(*) FROM class_members x JOIN users u ON u.id = x.user_id AND u.deleted_at IS NULL
         WHERE x.class_id = c.id AND x.role = 'TEACHER' AND x.suspended_at IS NULL)::int AS teacher_count
FROM classes c
JOIN orgs o ON o.id = c.org_id AND o.deleted_at IS NULL
LEFT JOIN class_members cm ON cm.class_id = c.id AND cm.user_id = sqlc.arg(user_id) AND cm.suspended_at IS NULL
WHERE c.org_id = sqlc.arg(org_id)
  AND (sqlc.arg(is_admin)::boolean OR cm.user_id IS NOT NULL)
  AND (sqlc.arg(include_archived)::boolean OR c.archived_at IS NULL)
ORDER BY c.created_at;

-- name: ListMyClasses :many
SELECT c.id, c.org_id, c.name, c.grade, c.subject_id, c.allow_mistake_detail, c.created_at, c.archived_at,
       o.name AS org_name, cm.role AS class_role,
       cm.share_mistake_detail AS my_share_mistake_detail,
       cm.stats_consent_at AS my_stats_consent_at,
       (SELECT count(*) FROM class_members x JOIN users u ON u.id = x.user_id AND u.deleted_at IS NULL
         WHERE x.class_id = c.id AND x.role = 'STUDENT' AND x.suspended_at IS NULL)::int AS student_count,
       (SELECT count(*) FROM class_members x JOIN users u ON u.id = x.user_id AND u.deleted_at IS NULL
         WHERE x.class_id = c.id AND x.role = 'TEACHER' AND x.suspended_at IS NULL)::int AS teacher_count
FROM class_members cm
JOIN classes c ON c.id = cm.class_id AND c.archived_at IS NULL
JOIN orgs o ON o.id = c.org_id AND o.deleted_at IS NULL
WHERE cm.user_id = $1 AND cm.suspended_at IS NULL
ORDER BY c.created_at;

-- name: UpdateClass :exec
UPDATE classes SET
    name = coalesce(sqlc.narg(name), name),
    grade = coalesce(sqlc.narg(grade), grade),
    allow_mistake_detail = coalesce(sqlc.narg(allow_mistake_detail), allow_mistake_detail),
    updated_at = now()
WHERE id = sqlc.arg(id);

-- name: ArchiveClass :exec
UPDATE classes SET archived_at = coalesce(archived_at, now()), updated_at = now() WHERE id = $1;

-- name: ListClassMembers :many
SELECT cm.user_id, coalesce(u.nickname, '')::text AS nickname, coalesce(u.grade, 0)::smallint AS grade,
       cm.role, cm.joined_at, cm.stats_consent_at, cm.share_mistake_detail
FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
WHERE cm.class_id = sqlc.arg(class_id) AND cm.suspended_at IS NULL
  AND (sqlc.arg(role)::text = '' OR cm.role = sqlc.arg(role)::text)
ORDER BY cm.role DESC, cm.joined_at;

-- name: GetClassMember :one
SELECT cm.user_id, coalesce(u.nickname, '')::text AS nickname, coalesce(u.grade, 0)::smallint AS grade,
       cm.role, cm.joined_at, cm.stats_consent_at, cm.share_mistake_detail
FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
WHERE cm.class_id = $1 AND cm.user_id = $2 AND cm.suspended_at IS NULL;

-- name: DeleteClassMember :execrows
DELETE FROM class_members WHERE class_id = $1 AND user_id = $2;

-- name: SetMemberDetailConsent :execrows
UPDATE class_members SET share_mistake_detail = $3 WHERE class_id = $1 AND user_id = $2 AND role = 'STUDENT';

-- name: CountClassStudents :one
SELECT count(*)::int FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
WHERE cm.class_id = $1 AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL;

-- name: CountClassStatsStudents :one
-- 计入统计的学生：在册、未挂起、入班满任期（joined_at <= $2）。
SELECT count(*)::int FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
WHERE cm.class_id = $1 AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL AND cm.joined_at <= $2::timestamptz;

-- name: GetClassStatsSnapshot :one
SELECT snapshot_at, payload FROM class_stats_snapshots
WHERE class_id = $1 AND window_days = $2 AND subject_id = $3;

-- name: UpsertClassStatsSnapshot :exec
INSERT INTO class_stats_snapshots (class_id, window_days, subject_id, snapshot_at, payload)
VALUES ($1, $2, $3, $4, $5)
ON CONFLICT (class_id, window_days, subject_id) DO UPDATE SET snapshot_at = EXCLUDED.snapshot_at, payload = EXCLUDED.payload;

-- name: RecordClassDeparture :exec
-- 学生退班/被移出：记冷却起点（重复退班以最近一次为准）。
INSERT INTO class_departures (class_id, user_id) VALUES ($1, $2)
ON CONFLICT (class_id, user_id) DO UPDATE SET left_at = now();

-- name: RecordOrgClassDepartures :exec
-- 退出组织：该用户在组织内所有班级的学生身份都记冷却。
INSERT INTO class_departures (class_id, user_id)
SELECT cm.class_id, cm.user_id FROM class_members cm
WHERE cm.org_id = $1 AND cm.user_id = $2 AND cm.role = 'STUDENT'
ON CONFLICT (class_id, user_id) DO UPDATE SET left_at = now();

-- name: GetClassDepartureAt :one
SELECT left_at FROM class_departures WHERE class_id = $1 AND user_id = $2;

-- name: DeleteExpiredClassDepartures :execrows
DELETE FROM class_departures WHERE left_at < $1;

-- name: DeleteClassDeparturesByUser :exec
DELETE FROM class_departures WHERE user_id = $1;

-- name: AnonymizeAssignmentsInClass :exec
UPDATE assignment_students s
SET user_id = NULL, practice_set_id = NULL, anonymized_at = now(), updated_at = now()
FROM assignments a
WHERE a.id = s.assignment_id AND a.class_id = $1 AND s.user_id = $2;

-- ===================== 邀请码 =====================

-- name: InsertInvite :one
INSERT INTO invite_codes (code, org_id, class_id, role, max_uses, expires_at, created_by)
VALUES (sqlc.arg(code), sqlc.arg(org_id), sqlc.narg(class_id), sqlc.arg(role), sqlc.arg(max_uses), sqlc.arg(expires_at), sqlc.arg(created_by)) RETURNING *;

-- name: ListInvitesByClass :many
SELECT * FROM invite_codes WHERE class_id = $1 ORDER BY created_at DESC;

-- name: ListOrgLevelInvites :many
SELECT * FROM invite_codes WHERE org_id = $1 AND class_id IS NULL ORDER BY created_at DESC;

-- name: GetInviteByID :one
SELECT * FROM invite_codes WHERE id = $1;

-- name: RevokeInvite :one
UPDATE invite_codes SET revoked_at = coalesce(revoked_at, now()) WHERE id = $1 RETURNING *;

-- name: GetInviteByCode :one
SELECT * FROM invite_codes WHERE code = $1;

-- name: LockInviteByCode :one
SELECT * FROM invite_codes WHERE code = $1 FOR UPDATE;

-- name: BumpInviteUse :exec
UPDATE invite_codes SET use_count = use_count + 1 WHERE id = $1;

-- name: InsertRedemption :exec
INSERT INTO invite_redemptions (invite_id, user_id) VALUES ($1, $2) ON CONFLICT DO NOTHING;

-- name: GetInviteTarget :one
SELECT o.name AS org_name, coalesce(c.name, '')::text AS class_name, (c.archived_at IS NOT NULL)::boolean AS class_archived,
       (o.archived_at IS NOT NULL)::boolean AS org_archived
FROM orgs o LEFT JOIN classes c ON c.id = sqlc.narg(class_id)::uuid
WHERE o.id = sqlc.arg(org_id) AND o.deleted_at IS NULL;

-- name: ListClassTeacherNicknames :many
SELECT coalesce(u.nickname, '')::text AS nickname
FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
WHERE cm.class_id = $1 AND cm.role = 'TEACHER' AND cm.suspended_at IS NULL ORDER BY cm.joined_at;

-- name: ListOrgAdminNicknames :many
SELECT coalesce(u.nickname, '')::text AS nickname
FROM org_members m JOIN users u ON u.id = m.user_id AND u.deleted_at IS NULL
WHERE m.org_id = $1 AND m.role = 'ORG_ADMIN' AND m.suspended_at IS NULL ORDER BY m.joined_at;

-- ===================== 班级聚合统计（只读跨服务表，仅聚合） =====================

-- name: GetClassMistakeTotals :one
SELECT count(*)::int AS total_mistakes,
       (count(*) FILTER (WHERE m.mastery <> 'MASTERED'))::int AS unmastered_mistakes,
       (count(*) FILTER (WHERE m.created_at >= $2))::int AS new_mistakes,
       (count(*) FILTER (WHERE m.mastery = 'MASTERED' AND m.mastery_changed_at >= $2))::int AS mastered_in_window
FROM mistakes m
WHERE m.deleted_at IS NULL AND m.archived_at IS NULL
  AND ($3::smallint = 0 OR m.subject_id = $3)
  AND m.user_id IN (SELECT cm.user_id FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
                    WHERE cm.class_id = $1 AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL AND cm.joined_at <= $4::timestamptz);

-- name: GetClassReviewTotals :one
SELECT count(*)::int AS reviews_done,
       count(DISTINCT rl.user_id)::int AS students_reviewed
FROM review_logs rl
JOIN mistakes m ON m.id = rl.mistake_id
WHERE rl.reviewed_at >= $2
  AND ($3::smallint = 0 OR m.subject_id = $3)
  AND rl.user_id IN (SELECT cm.user_id FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
                     WHERE cm.class_id = $1 AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL AND cm.joined_at <= $4::timestamptz);

-- name: GetClassOverdueReviews :one
SELECT count(*)::int
FROM review_plans rp
JOIN mistakes m ON m.id = rp.mistake_id AND m.deleted_at IS NULL AND m.archived_at IS NULL AND m.mastery <> 'MASTERED'
WHERE rp.next_review_at < now()
  AND ($2::smallint = 0 OR m.subject_id = $2)
  AND rp.user_id IN (SELECT cm.user_id FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
                     WHERE cm.class_id = $1 AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL AND cm.joined_at <= $3::timestamptz);

-- name: ListClassKpWeakness :many
SELECT mk.kp_id,
       kp.name AS kp_name,
       (count(DISTINCT m.user_id) FILTER (WHERE m.mastery <> 'MASTERED'))::int AS students_affected,
       count(*)::int AS mistake_count,
       (count(*) FILTER (WHERE m.mastery <> 'MASTERED'))::int AS unmastered_count,
       coalesce(sum(rp.lapse_count), 0)::bigint AS total_lapses,
       ((count(*) FILTER (WHERE m.mastery <> 'MASTERED')) * 2 + coalesce(sum(rp.lapse_count), 0))::float8 AS weakness_score
FROM mistakes m
JOIN mistake_kps mk ON mk.mistake_id = m.id AND mk.deleted_at IS NULL
JOIN knowledge_points kp ON kp.id = mk.kp_id
LEFT JOIN review_plans rp ON rp.mistake_id = m.id
WHERE m.deleted_at IS NULL AND m.archived_at IS NULL
  AND ($2::smallint = 0 OR kp.subject_id = $2)
  AND m.user_id IN (SELECT cm.user_id FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
                    WHERE cm.class_id = $1 AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL AND cm.joined_at <= $5::timestamptz)
GROUP BY mk.kp_id, kp.name
HAVING (count(DISTINCT m.user_id) FILTER (WHERE m.mastery <> 'MASTERED')) >= $4::int
ORDER BY weakness_score DESC, mk.kp_id
LIMIT $3;

-- ===================== 作业 =====================

-- name: GetKpName :one
SELECT name FROM knowledge_points WHERE id = $1;

-- name: InsertAssignment :one
INSERT INTO assignments (
    class_id, org_id, title, kp_id, per_mistake, time_limit_s, due_at, created_by, reminder_offsets_hours,
    kind, bank_paper_id, bank_paper_revision, bank_paper_title, answer_review_enabled)
VALUES (
    sqlc.arg(class_id), sqlc.arg(org_id), sqlc.arg(title), sqlc.narg(kp_id), sqlc.arg(per_mistake),
    sqlc.narg(time_limit_s), sqlc.narg(due_at), sqlc.arg(created_by), sqlc.arg(reminder_offsets_hours)::smallint[],
    sqlc.arg(kind), sqlc.narg(bank_paper_id), sqlc.narg(bank_paper_revision), sqlc.narg(bank_paper_title),
    sqlc.arg(answer_review_enabled))
RETURNING *;

-- name: ListClassStudentIDs :many
SELECT cm.user_id FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
WHERE cm.class_id = $1 AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL ORDER BY cm.joined_at;

-- name: ListDispatchTargets :many
-- 尚无派发记录或上次 FAILED 的班级学生（重新派发用）。
SELECT cm.user_id
FROM class_members cm JOIN users u ON u.id = cm.user_id AND u.deleted_at IS NULL
LEFT JOIN assignment_students s ON s.assignment_id = $2 AND s.user_id = cm.user_id
WHERE cm.class_id = $1 AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL AND (s.id IS NULL OR s.status = 'FAILED')
ORDER BY cm.joined_at;

-- name: UpsertAssignmentStudent :exec
INSERT INTO assignment_students (assignment_id, user_id, practice_set_id, status, fail_code)
VALUES (sqlc.arg(assignment_id), sqlc.arg(user_id), sqlc.narg(practice_set_id), sqlc.arg(status), sqlc.narg(fail_code))
ON CONFLICT (assignment_id, user_id) WHERE user_id IS NOT NULL DO UPDATE
SET practice_set_id = EXCLUDED.practice_set_id, status = EXCLUDED.status,
    fail_code = EXCLUDED.fail_code, updated_at = now();

-- name: GetAssignmentCtx :one
SELECT a.id, a.class_id, a.title, a.kp_id, a.per_mistake, a.time_limit_s, a.due_at, a.created_at, a.withdrawn_at,
       a.reminder_offsets_hours, a.reminders_set_at, a.created_by,
       a.kind, a.bank_paper_id, a.bank_paper_revision, a.bank_paper_title, a.answer_review_enabled,
       kp.name AS kp_name, c.name AS class_name
FROM assignments a
JOIN classes c ON c.id = a.class_id
LEFT JOIN knowledge_points kp ON kp.id = a.kp_id
WHERE a.id = $1;

-- name: ListAssignmentsByClass :many
SELECT a.id, a.class_id, a.title, a.kp_id, a.per_mistake, a.time_limit_s, a.due_at, a.created_at, a.withdrawn_at,
       a.reminder_offsets_hours,
       a.kind, a.bank_paper_id, a.bank_paper_revision, a.bank_paper_title, a.answer_review_enabled,
       kp.name AS kp_name, c.name AS class_name,
       count(s.id)::int AS total,
       (count(s.id) FILTER (WHERE s.status = 'ASSIGNED'))::int AS assigned,
       (count(s.id) FILTER (WHERE s.status = 'FAILED'))::int AS failed,
       (count(s.id) FILTER (WHERE ps.status::text = 'IN_PROGRESS'))::int AS in_progress,
       (count(s.id) FILTER (WHERE ps.status::text = 'FINISHED'))::int AS finished,
       (count(ps.score))::int AS scored,
       coalesce(avg(ps.score), 0)::float8 AS avg_score
FROM assignments a
JOIN classes c ON c.id = a.class_id
LEFT JOIN knowledge_points kp ON kp.id = a.kp_id
LEFT JOIN assignment_students s ON s.assignment_id = a.id
LEFT JOIN practice_sets ps ON ps.id = s.practice_set_id AND s.suspended_at IS NULL
WHERE a.class_id = $1
GROUP BY a.id, kp.name, c.name
ORDER BY a.created_at DESC;

-- name: GetAssignmentProgress :one
SELECT count(s.id)::int AS total,
       (count(s.id) FILTER (WHERE s.status = 'ASSIGNED'))::int AS assigned,
       (count(s.id) FILTER (WHERE s.status = 'FAILED'))::int AS failed,
       (count(s.id) FILTER (WHERE ps.status::text = 'IN_PROGRESS'))::int AS in_progress,
       (count(s.id) FILTER (WHERE ps.status::text = 'FINISHED'))::int AS finished,
       (count(ps.score))::int AS scored,
       coalesce(avg(ps.score), 0)::float8 AS avg_score
FROM assignment_students s
LEFT JOIN practice_sets ps ON ps.id = s.practice_set_id AND s.suspended_at IS NULL
WHERE s.assignment_id = $1;

-- name: ListAssignmentStudents :many
-- 教师视角全员明细（含已匿名化/挂起行：user_id 为空，不带成绩）。
SELECT s.user_id, coalesce(u.nickname, '')::text AS nickname,
       s.status, coalesce(s.fail_code, '')::text AS fail_code,
       s.practice_set_id,
       coalesce(ps.status::text, '')::text AS practice_status, ps.score, ps.finished_at,
       (s.suspended_at IS NOT NULL)::boolean AS suspended
FROM assignment_students s
LEFT JOIN users u ON u.id = s.user_id AND u.deleted_at IS NULL
LEFT JOIN practice_sets ps ON ps.id = s.practice_set_id AND s.suspended_at IS NULL
WHERE s.assignment_id = $1
ORDER BY (s.user_id IS NULL OR s.suspended_at IS NOT NULL), u.nickname, s.created_at;

-- name: GetMyAssignmentStudent :one
SELECT s.user_id, ''::text AS nickname, s.status, coalesce(s.fail_code, '')::text AS fail_code,
       s.practice_set_id, coalesce(ps.status::text, '')::text AS practice_status, ps.score, ps.finished_at,
       (s.answer_share_consent_at IS NOT NULL)::boolean AS answer_shared
FROM assignment_students s
LEFT JOIN practice_sets ps ON ps.id = s.practice_set_id
WHERE s.assignment_id = $1 AND s.user_id = $2 AND s.suspended_at IS NULL;

-- name: ListMyAssignmentRows :many
-- 学生视角：只返回本人的作业行（班级成员仍在班才可见）。
SELECT a.id, a.class_id, a.title, a.kp_id, a.per_mistake, a.time_limit_s, a.due_at, a.created_at, a.withdrawn_at,
       a.kind, a.bank_paper_id, a.bank_paper_revision, a.bank_paper_title, a.answer_review_enabled,
       kp.name AS kp_name, c.name AS class_name,
       s.status, coalesce(s.fail_code, '')::text AS fail_code, s.practice_set_id,
       coalesce(ps.status::text, '')::text AS practice_status, ps.score, ps.finished_at,
       (s.answer_share_consent_at IS NOT NULL)::boolean AS answer_shared
FROM assignment_students s
JOIN assignments a ON a.id = s.assignment_id
JOIN classes c ON c.id = a.class_id AND c.archived_at IS NULL
JOIN class_members cm ON cm.class_id = a.class_id AND cm.user_id = s.user_id AND cm.suspended_at IS NULL
LEFT JOIN knowledge_points kp ON kp.id = a.kp_id
LEFT JOIN practice_sets ps ON ps.id = s.practice_set_id
WHERE s.user_id = $1 AND s.suspended_at IS NULL AND a.withdrawn_at IS NULL
ORDER BY a.created_at DESC;

-- name: WithdrawAssignment :exec
UPDATE assignments SET withdrawn_at = coalesce(withdrawn_at, now()) WHERE id = $1;

-- name: SetAssignmentAnswerShare :execrows
UPDATE assignment_students
SET answer_share_consent_at = CASE WHEN sqlc.arg(shared)::bool THEN coalesce(answer_share_consent_at, now()) ELSE NULL END,
    updated_at = now()
WHERE assignment_id = sqlc.arg(assignment_id) AND user_id = sqlc.arg(user_id) AND suspended_at IS NULL;

-- name: GetAssignmentAnswerShare :one
SELECT a.answer_review_enabled, a.class_id, s.practice_set_id, s.answer_share_consent_at, s.user_id
FROM assignments a
JOIN assignment_students s ON s.assignment_id = a.id
WHERE a.id = sqlc.arg(assignment_id) AND s.user_id = sqlc.arg(user_id) AND s.suspended_at IS NULL;

-- ===================== 作业提醒 =====================

-- name: ClaimAssignmentReminder :execrows
-- 与 outbox 事件同事务调用：返回 1 = 本次抢到发送权，0 = 已发过（幂等）。
-- offset_hours 仅 DUE_SOON 使用（每个偏移各占一行），其它 kind 传 0。
INSERT INTO assignment_reminders (assignment_id, user_id, kind, offset_hours) VALUES ($1, $2, $3, $4)
ON CONFLICT DO NOTHING;

-- name: UpdateAssignmentSchedule :execrows
-- PATCH：改截止时间与提醒偏移，并把提醒计划生效时刻重置为 now()；已撤回的作业不改（返回 0 行）。
UPDATE assignments SET due_at = sqlc.narg(due_at), reminder_offsets_hours = sqlc.arg(reminder_offsets_hours)::smallint[],
       reminders_set_at = now()
WHERE id = sqlc.arg(id) AND withdrawn_at IS NULL;

-- name: DeleteAssignmentReminder :exec
DELETE FROM assignment_reminders WHERE assignment_id = $1 AND user_id = $2 AND kind = $3;

-- name: ListAssignedStudentIDs :many
-- 已成功派发、仍在册的学生（改期后重新排提醒用；资格仍以触发时复核为准）。
SELECT s.user_id::uuid AS user_id FROM assignment_students s
WHERE s.assignment_id = $1 AND s.user_id IS NOT NULL AND s.suspended_at IS NULL AND s.status = 'ASSIGNED';

-- name: GetAssignedPushTarget :one
-- 「新作业」推送资格：作业未撤回、班级/组织未归档、学生仍在册且未挂起、派发成功。
SELECT a.id AS assignment_id, a.class_id, a.title, a.due_at, c.name AS class_name, s.practice_set_id
FROM assignments a
JOIN classes c ON c.id = a.class_id AND c.archived_at IS NULL
JOIN orgs o ON o.id = c.org_id AND o.deleted_at IS NULL AND o.archived_at IS NULL
JOIN assignment_students s ON s.assignment_id = a.id AND s.user_id = sqlc.arg(user_id) AND s.suspended_at IS NULL
     AND s.status = 'ASSIGNED' AND s.practice_set_id IS NOT NULL
JOIN class_members cm ON cm.class_id = a.class_id AND cm.user_id = s.user_id AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL
JOIN users u ON u.id = s.user_id AND u.deleted_at IS NULL
WHERE a.id = sqlc.arg(assignment_id) AND a.withdrawn_at IS NULL;

-- name: GetDueSoonTarget :one
-- 「即将截止」推送资格 = 新作业资格 + 有截止时间且未过 + 练习集未完成（FINISHED）也未失败（FAILED）。
SELECT a.id AS assignment_id, a.class_id, a.title, a.due_at, a.reminder_offsets_hours, c.name AS class_name, s.practice_set_id
FROM assignments a
JOIN classes c ON c.id = a.class_id AND c.archived_at IS NULL
JOIN orgs o ON o.id = c.org_id AND o.deleted_at IS NULL AND o.archived_at IS NULL
JOIN assignment_students s ON s.assignment_id = a.id AND s.user_id = sqlc.arg(user_id) AND s.suspended_at IS NULL
     AND s.status = 'ASSIGNED' AND s.practice_set_id IS NOT NULL
JOIN class_members cm ON cm.class_id = a.class_id AND cm.user_id = s.user_id AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL
JOIN users u ON u.id = s.user_id AND u.deleted_at IS NULL
JOIN practice_sets ps ON ps.id = s.practice_set_id AND ps.status::text NOT IN ('FINISHED', 'FAILED')
WHERE a.id = sqlc.arg(assignment_id) AND a.withdrawn_at IS NULL AND a.due_at IS NOT NULL AND a.due_at > now();

-- name: ListDueSoonCandidates :many
-- 兜底扫描（Redis 队列消息丢失 / 未配置 Redis）：每个已到点（due-偏移 <= now < due）、尚未提醒的 (学生, 偏移)，
-- 且该偏移时间点晚于「学生派发 / 计划生效」时间（之前就已错过的偏移不补发）。
-- 资格以 GetDueSoonTarget 复核为准，这里只做粗筛；同一学生多个偏移同时到点时由 processDueSoon 只推最近的一个。
SELECT s.assignment_id, s.user_id::uuid AS user_id, o.h::int AS offset_hours
FROM assignments a
JOIN assignment_students s ON s.assignment_id = a.id AND s.user_id IS NOT NULL AND s.suspended_at IS NULL AND s.status = 'ASSIGNED'
CROSS JOIN LATERAL unnest(a.reminder_offsets_hours) AS o(h)
WHERE a.withdrawn_at IS NULL AND a.due_at IS NOT NULL
  AND a.due_at > now() AND a.due_at - make_interval(hours => o.h::int) <= now()
  AND greatest(s.created_at, a.reminders_set_at) < a.due_at - make_interval(hours => o.h::int)
  AND NOT EXISTS (SELECT 1 FROM assignment_reminders r
                  WHERE r.assignment_id = a.id AND r.user_id = s.user_id AND r.kind = 'DUE_SOON' AND r.offset_hours = o.h::int)
ORDER BY a.due_at, o.h DESC
LIMIT 500;

-- name: ListNudgeTargets :many
-- 催交对象 = 仍在册、已成功派发、练习集未完成（非 FINISHED / FAILED）的学生；撤回作业无对象。
SELECT s.user_id::uuid AS user_id, s.practice_set_id::uuid AS practice_set_id
FROM assignments a
JOIN classes c ON c.id = a.class_id AND c.archived_at IS NULL
JOIN orgs o ON o.id = c.org_id AND o.deleted_at IS NULL AND o.archived_at IS NULL
JOIN assignment_students s ON s.assignment_id = a.id AND s.user_id IS NOT NULL AND s.suspended_at IS NULL
     AND s.status = 'ASSIGNED' AND s.practice_set_id IS NOT NULL
JOIN class_members cm ON cm.class_id = a.class_id AND cm.user_id = s.user_id AND cm.role = 'STUDENT' AND cm.suspended_at IS NULL
JOIN users u ON u.id = s.user_id AND u.deleted_at IS NULL
JOIN practice_sets ps ON ps.id = s.practice_set_id AND ps.status::text NOT IN ('FINISHED', 'FAILED')
WHERE a.id = $1 AND a.withdrawn_at IS NULL
ORDER BY s.created_at;

-- name: ClaimAssignmentNudge :one
-- 原子限流：距上次催交不足 cooldown_s 秒时不更新、不返回行（pgx.ErrNoRows）；并发时后到者在行锁上等待后重新判断。
-- 返回本次催交序号（参与 outbox 事件 ID）。
INSERT INTO assignment_nudges (assignment_id, last_nudged_at) VALUES (sqlc.arg(assignment_id), now())
ON CONFLICT (assignment_id) DO UPDATE
SET last_nudged_at = now(), nudge_count = assignment_nudges.nudge_count + 1
WHERE assignment_nudges.last_nudged_at <= now() - make_interval(secs => sqlc.arg(cooldown_s)::float8)
RETURNING nudge_count;

-- name: GetNudgeRetryAfter :one
-- 距可再次催交还需的秒数（至少 1）。
SELECT greatest(1, ceil(extract(epoch FROM (last_nudged_at + make_interval(secs => sqlc.arg(cooldown_s)::float8) - now()))))::int AS retry_after_s
FROM assignment_nudges WHERE assignment_id = sqlc.arg(assignment_id);

-- name: GetDueSummaryTarget :one
-- 教师汇总资格：作业未撤回、已过截止、班级/组织未归档、布置教师仍在组织内且未挂起。
-- total = 仍在册（未匿名化/挂起）的被布置学生；finished = 其中练习集已 FINISHED。只出聚合计数。
SELECT a.id AS assignment_id, a.class_id, a.title, a.due_at, a.created_by, c.name AS class_name,
       (count(s.id) FILTER (WHERE s.user_id IS NOT NULL AND s.suspended_at IS NULL))::int AS total,
       (count(s.id) FILTER (WHERE s.user_id IS NOT NULL AND s.suspended_at IS NULL AND ps.status::text = 'FINISHED'))::int AS finished
FROM assignments a
JOIN classes c ON c.id = a.class_id AND c.archived_at IS NULL
JOIN orgs o ON o.id = c.org_id AND o.deleted_at IS NULL AND o.archived_at IS NULL
JOIN org_members om ON om.org_id = a.org_id AND om.user_id = a.created_by AND om.suspended_at IS NULL
     AND om.role IN ('ORG_ADMIN', 'TEACHER')
JOIN users u ON u.id = a.created_by AND u.deleted_at IS NULL
LEFT JOIN assignment_students s ON s.assignment_id = a.id
LEFT JOIN practice_sets ps ON ps.id = s.practice_set_id
WHERE a.id = $1 AND a.withdrawn_at IS NULL AND a.due_at IS NOT NULL AND a.due_at <= now()
GROUP BY a.id, c.name;

-- name: ListDueSummaryCandidates :many
-- 兜底扫描：已过截止（3 天内，避免停机恢复后补发过时汇总）、尚未发汇总的作业。
SELECT a.id FROM assignments a
WHERE a.withdrawn_at IS NULL AND a.due_at IS NOT NULL
  AND a.due_at <= now() AND a.due_at > now() - interval '3 days'
  AND NOT EXISTS (SELECT 1 FROM assignment_reminders r
                  WHERE r.assignment_id = a.id AND r.user_id = a.created_by AND r.kind = 'DUE_SUMMARY')
ORDER BY a.due_at
LIMIT 200;

-- ===================== 注销（挂起 / 恢复 / 清除）与孤儿组织 =====================

-- name: SuspendClassMembersByUser :execrows
UPDATE class_members SET suspended_at = coalesce(suspended_at, now()) WHERE user_id = $1;

-- name: SuspendOrgMembersByUser :execrows
UPDATE org_members SET suspended_at = coalesce(suspended_at, now()) WHERE user_id = $1;

-- name: SuspendAssignmentsByUser :exec
UPDATE assignment_students SET suspended_at = coalesce(suspended_at, now()), updated_at = now()
WHERE user_id = $1;

-- name: UnsuspendClassMembersByUser :execrows
UPDATE class_members SET suspended_at = NULL WHERE user_id = $1 AND suspended_at IS NOT NULL;

-- name: UnsuspendOrgMembersByUser :execrows
-- 挂起时若已晋升继任者，restore_role 记录回归角色（TEACHER）。
UPDATE org_members SET role = coalesce(restore_role, role), restore_role = NULL, suspended_at = NULL
WHERE user_id = $1 AND suspended_at IS NOT NULL;

-- name: UnsuspendAssignmentsByUser :exec
UPDATE assignment_students SET suspended_at = NULL, updated_at = now()
WHERE user_id = $1 AND suspended_at IS NOT NULL;

-- name: LockOrg :one
SELECT id FROM orgs WHERE id = $1 FOR UPDATE;

-- name: ListActiveAdminOrgsOfUser :many
-- 用户当前（未挂起）担任 ORG_ADMIN 的组织，按 id 排序以保证加锁顺序确定。
SELECT org_id FROM org_members WHERE user_id = $1 AND role = 'ORG_ADMIN' AND suspended_at IS NULL ORDER BY org_id;

-- name: CountOtherActiveAdmins :one
SELECT count(*)::int FROM org_members m
JOIN users u ON u.id = m.user_id AND u.deleted_at IS NULL
WHERE m.org_id = $1 AND m.role = 'ORG_ADMIN' AND m.suspended_at IS NULL AND m.user_id <> $2;

-- name: FindSuccessorTeacher :one
-- 任期最长（org_members.joined_at 最早，user_id 兜底）的在任教师。
SELECT m.user_id FROM org_members m
JOIN users u ON u.id = m.user_id AND u.deleted_at IS NULL
WHERE m.org_id = $1 AND m.role = 'TEACHER' AND m.suspended_at IS NULL AND m.user_id <> $2
ORDER BY m.joined_at, m.user_id LIMIT 1;

-- name: PromoteOrgAdmin :exec
UPDATE org_members SET role = 'ORG_ADMIN' WHERE org_id = $1 AND user_id = $2;

-- name: SetOrgMemberRestoreRole :exec
UPDATE org_members SET restore_role = $3 WHERE org_id = $1 AND user_id = $2;

-- name: ArchiveOrgNoAdmin :exec
UPDATE orgs SET archived_at = now(), archive_reason = 'NO_ADMIN', updated_at = now()
WHERE id = $1 AND archived_at IS NULL;

-- name: ArchiveOrgClassesNoAdmin :exec
UPDATE classes SET archived_at = now(), archive_reason = 'ORG_NO_ADMIN', updated_at = now()
WHERE org_id = $1 AND archived_at IS NULL;

-- name: ListNoAdminOrgsOfAdmin :many
-- 恢复后：该用户（已解除挂起）作为 ORG_ADMIN 的、因无管理员被动归档的组织。
SELECT o.id FROM orgs o
JOIN org_members m ON m.org_id = o.id AND m.user_id = $1 AND m.role = 'ORG_ADMIN' AND m.suspended_at IS NULL
WHERE o.archive_reason = 'NO_ADMIN'
ORDER BY o.id;

-- name: UnarchiveOrgNoAdmin :exec
UPDATE orgs SET archived_at = NULL, archive_reason = NULL, updated_at = now() WHERE id = $1 AND archive_reason = 'NO_ADMIN';

-- name: UnarchiveOrgClassesNoAdmin :exec
UPDATE classes SET archived_at = NULL, archive_reason = NULL, updated_at = now()
WHERE org_id = $1 AND archive_reason = 'ORG_NO_ADMIN';

-- name: AnonymizeAssignmentsByUser :exec
UPDATE assignment_students
SET user_id = NULL, practice_set_id = NULL, anonymized_at = now(), updated_at = now()
WHERE user_id = $1;

-- name: DeleteClassMembersByUser :execrows
DELETE FROM class_members WHERE user_id = $1;

-- name: DeleteOrgMembersByUser :execrows
DELETE FROM org_members WHERE user_id = $1;

-- name: GetUserDeletedAt :one
SELECT deleted_at FROM users WHERE id = $1;

-- name: ListDeletedUsersWithMemberships :many
-- 兜底扫描：(a) 冷静期已满（deleted_at <= $1）仍有成员关系/作业行 → 清除；
-- (b) 冷静期内但存在未挂起的行（user.deleted 事件未达）→ 挂起。
SELECT u.id, u.deleted_at FROM users u
WHERE u.deleted_at IS NOT NULL
  AND ((u.deleted_at <= $1
        AND (EXISTS (SELECT 1 FROM class_members c WHERE c.user_id = u.id)
          OR EXISTS (SELECT 1 FROM org_members o WHERE o.user_id = u.id)
          OR EXISTS (SELECT 1 FROM assignment_students a WHERE a.user_id = u.id)))
    OR EXISTS (SELECT 1 FROM class_members c WHERE c.user_id = u.id AND c.suspended_at IS NULL)
    OR EXISTS (SELECT 1 FROM org_members o WHERE o.user_id = u.id AND o.suspended_at IS NULL)
    OR EXISTS (SELECT 1 FROM assignment_students a WHERE a.user_id = u.id AND a.suspended_at IS NULL))
ORDER BY u.deleted_at
LIMIT 200;

-- name: ListOrgIDsOfUser :many
SELECT org_id FROM org_members WHERE user_id = $1 ORDER BY org_id;

-- name: ListRestoredUsersWithSuspended :many
-- 兜底扫描：账号已恢复但成员关系仍挂起的用户（user.restored 事件未达时）。
SELECT u.id FROM users u
WHERE u.deleted_at IS NULL
  AND (EXISTS (SELECT 1 FROM class_members c WHERE c.user_id = u.id AND c.suspended_at IS NOT NULL)
    OR EXISTS (SELECT 1 FROM org_members o WHERE o.user_id = u.id AND o.suspended_at IS NOT NULL)
    OR EXISTS (SELECT 1 FROM assignment_students a WHERE a.user_id = u.id AND a.suspended_at IS NOT NULL))
LIMIT 200;

-- name: MarkEventProcessed :one
INSERT INTO processed_events (event_id, consumer) VALUES ($1, $2)
ON CONFLICT DO NOTHING RETURNING event_id::text;
