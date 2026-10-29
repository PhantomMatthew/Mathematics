package server

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/services/org/internal/rbac"
	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

const (
	nudgeTTL = 24 * time.Hour
	// nudgeExpiredGrace 截止超过该时长的作业不再允许催交。
	nudgeExpiredGrace = 7 * 24 * time.Hour
)

// UpdateAssignment 教师改截止时间 / 提醒偏移：已撤回 409；改后按新计划重排队列。
// 已发出的 (学生, 偏移) 由 assignment_reminders 去重，不会因改期重复推送；已不再适用的陈旧队列消息触发时被跳过。
func (s *OrgServer) UpdateAssignment(ctx context.Context, req *orgv1.UpdateAssignmentRequest) (*orgv1.Assignment, error) {
	_, id, row, actor, err := s.assignmentActor(ctx, req.AssignmentId)
	if err != nil {
		return nil, err
	}
	if !rbac.Allowed(actor, rbac.AssignManage) {
		return nil, errForbidden("FORBIDDEN", "当前角色无权操作作业")
	}
	if row.ArchivedAt.Valid {
		return nil, errPrecond("CLASS_ARCHIVED", "班级已归档")
	}
	if !req.SetDueAt && !req.SetReminderOffsets {
		return nil, errBadRequest("至少提供 due_at 或 reminder_offsets_hours 之一")
	}
	q := sqlcdb.New(s.pool)
	a, err := q.GetAssignmentCtx(ctx, id)
	if err != nil {
		return nil, errInternal("get assignment", err)
	}
	if a.WithdrawnAt.Valid {
		return nil, status409("ASSIGNMENT_WITHDRAWN", "作业已撤回")
	}
	due, offsets := a.DueAt, a.ReminderOffsetsHours
	dueChanged := false
	if req.SetDueAt {
		if req.DueAt == nil {
			due = pgtype.Timestamptz{}
		} else {
			t := req.DueAt.AsTime()
			if !t.After(time.Now()) {
				return nil, errBadRequest("due_at 必须晚于当前时间")
			}
			due = pgtype.Timestamptz{Time: t, Valid: true}
		}
		dueChanged = due.Valid != a.DueAt.Valid || !due.Time.Equal(a.DueAt.Time)
	}
	if req.SetReminderOffsets {
		if offsets, err = normalizeOffsets(req.ReminderOffsetsHours); err != nil {
			return nil, err
		}
		if len(offsets) > 0 && !due.Valid {
			return nil, errBadRequest("设置 reminder_offsets_hours 需要作业有 due_at")
		}
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, errInternal("begin", err)
	}
	defer tx.Rollback(ctx) //nolint:errcheck
	tq := sqlcdb.New(tx)
	n, err := tq.UpdateAssignmentSchedule(ctx, sqlcdb.UpdateAssignmentScheduleParams{ID: id, DueAt: due, ReminderOffsetsHours: offsets})
	if err != nil {
		return nil, errInternal("update assignment", err)
	}
	if n == 0 {
		return nil, status409("ASSIGNMENT_WITHDRAWN", "作业已撤回")
	}
	if dueChanged {
		// 截止时间变了：教师汇总按新截止时间重发一次（旧截止时间的汇总已不适用）
		if err := tq.DeleteAssignmentReminder(ctx, sqlcdb.DeleteAssignmentReminderParams{AssignmentID: id, UserID: a.CreatedBy, Kind: kindDueSummary}); err != nil {
			return nil, errInternal("reset summary", err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, errInternal("commit", err)
	}

	if due.Valid {
		gctx := context.WithoutCancel(ctx)
		if users, lerr := q.ListAssignedStudentIDs(gctx, id); lerr != nil {
			return nil, errInternal("list assigned students", lerr)
		} else if len(users) > 0 {
			s.scheduleDueSoon(gctx, id, due.Time, offsets, users...)
		}
		s.scheduleSummary(gctx, id, due.Time)
	}
	return s.assignmentView(ctx, id, true, uuid.Nil, "", "")
}

// NudgeAssignment 教师一键催交：只向仍在册、未完成的学生推 assignment.nudge，返回数量（不含任何学生信息）。
// 限流：同一作业 nudgeCooldown 内最多 1 次，超出 ResourceExhausted NUDGE_TOO_SOON（网关映射 429，带 retry_after_s）。
// 没有可催对象时不消耗限流额度。
func (s *OrgServer) NudgeAssignment(ctx context.Context, req *orgv1.NudgeAssignmentRequest) (*orgv1.NudgeAssignmentResponse, error) {
	_, id, row, actor, err := s.assignmentActor(ctx, req.AssignmentId)
	if err != nil {
		return nil, err
	}
	if !rbac.Allowed(actor, rbac.AssignManage) {
		return nil, errForbidden("FORBIDDEN", "当前角色无权操作作业")
	}
	if row.ArchivedAt.Valid {
		return nil, errPrecond("CLASS_ARCHIVED", "班级已归档")
	}
	a, err := sqlcdb.New(s.pool).GetAssignmentCtx(ctx, id)
	if err != nil {
		return nil, errInternal("get assignment", err)
	}
	if a.WithdrawnAt.Valid {
		return nil, status409("ASSIGNMENT_WITHDRAWN", "作业已撤回")
	}
	if a.DueAt.Valid && time.Since(a.DueAt.Time) > nudgeExpiredGrace {
		return nil, errPrecond("ASSIGNMENT_EXPIRED", "作业已过期超过 7 天，不能再催交")
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, errInternal("begin", err)
	}
	defer tx.Rollback(ctx) //nolint:errcheck
	tq := sqlcdb.New(tx)
	targets, err := tq.ListNudgeTargets(ctx, id)
	if err != nil {
		return nil, errInternal("list nudge targets", err)
	}
	if len(targets) == 0 {
		return &orgv1.NudgeAssignmentResponse{}, nil
	}
	cooldown := s.nudgeCooldown.Seconds()
	seq, err := tq.ClaimAssignmentNudge(ctx, sqlcdb.ClaimAssignmentNudgeParams{AssignmentID: id, CooldownS: cooldown})
	if errors.Is(err, pgx.ErrNoRows) {
		wait, werr := sqlcdb.New(s.pool).GetNudgeRetryAfter(ctx, sqlcdb.GetNudgeRetryAfterParams{AssignmentID: id, CooldownS: cooldown})
		if werr != nil {
			wait = int32(cooldown)
		}
		return nil, status.Error(codes.ResourceExhausted, fmt.Sprintf("NUDGE_TOO_SOON: 催交过于频繁 retry_after_s=%d", wait))
	}
	if err != nil {
		return nil, errInternal("claim nudge", err)
	}
	pub := outbox.NewPublisher()
	exp := time.Now().Add(nudgeTTL)
	for _, t := range targets {
		n := eventbus.AssignmentNotice{
			AssignmentID: id.String(), ClassID: a.ClassID.String(), ClassName: a.ClassName, Title: a.Title,
			UserID: t.UserID.String(), PracticeSetID: t.PracticeSetID.String(), ExpiresAt: exp, NudgeSeq: int(seq),
		}
		if a.DueAt.Valid {
			d := a.DueAt.Time
			n.DueAt = &d
		}
		ev, err := eventbus.NewAssignmentEvent(eventbus.TopicAssignmentNudge, n)
		if err != nil {
			return nil, errInternal("build nudge event", err)
		}
		if err := pub.PublishTx(ctx, tx, eventbus.TopicAssignmentNudge, n.UserID, ev); err != nil {
			return nil, errInternal("publish nudge", err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, errInternal("commit", err)
	}
	return &orgv1.NudgeAssignmentResponse{Notified: int32(len(targets))}, nil
}
