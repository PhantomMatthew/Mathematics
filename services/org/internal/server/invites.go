package server

import (
	"context"
	"errors"
	"fmt"
	"math"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/protobuf/types/known/timestamppb"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/services/org/internal/invite"
	"github.com/phantommatthew/mathematics/services/org/internal/rbac"
	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

var sharedWithTeacher = []string{
	"错题数量与新增趋势（聚合）",
	"各知识点薄弱度分布（聚合）",
	"复习任务完成情况（聚合）",
	"老师布置作业的完成状态与得分",
}

func inviteProto(i sqlcdb.InviteCode, now time.Time) *orgv1.Invite {
	out := &orgv1.Invite{
		Id: i.ID.String(), Code: i.Code, OrgId: i.OrgID.String(), Role: i.Role,
		MaxUses: i.MaxUses, UseCount: i.UseCount,
		ExpiresAt: timestamppb.New(i.ExpiresAt), RevokedAt: tsPg(i.RevokedAt),
		CreatedAt: timestamppb.New(i.CreatedAt),
		Status: invite.Code{ExpiresAt: i.ExpiresAt, RevokedAt: revokedPtr(i.RevokedAt),
			MaxUses: int(i.MaxUses), UseCount: int(i.UseCount)}.StatusAt(now),
	}
	if i.ClassID.Valid {
		out.ClassId = uuid.UUID(i.ClassID.Bytes).String()
	}
	return out
}

func revokedPtr(t pgtype.Timestamptz) *time.Time {
	if !t.Valid {
		return nil
	}
	return &t.Time
}

func (s *OrgServer) CreateInvite(ctx context.Context, req *orgv1.CreateInviteRequest) (*orgv1.Invite, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	role := req.Role
	var orgID uuid.UUID
	var classID pgtype.UUID
	var actor rbac.Actor
	classScoped := req.ClassId != ""
	if classScoped {
		if role == "" {
			role = rbac.Student
		}
		var row sqlcdb.GetClassCtxRow
		_, row, actor, err = s.requireClass(ctx, req.ClassId, rbac.ClassView, true)
		if err != nil {
			return nil, err
		}
		orgID, classID = row.OrgID, pgUUID(row.ID)
	} else {
		if role == "" {
			role = rbac.Teacher
		}
		orgID, err = parseID(req.OrgId, "org_id")
		if err != nil {
			return nil, err
		}
		var orgRow sqlcdb.GetOrgForUserRow
		orgRow, actor, err = s.orgActor(ctx, uid, orgID)
		if err != nil {
			return nil, err
		}
		if orgRow.Archived {
			return nil, errPrecond("ORG_ARCHIVED", "组织已归档（只读）")
		}
	}
	if role != rbac.Teacher && role != rbac.Student {
		return nil, errBadRequest("role 必须是 TEACHER/STUDENT")
	}
	if !classScoped && role != rbac.Teacher {
		return nil, errBadRequest("组织级邀请只能邀请教师")
	}
	if !rbac.CanIssueInvite(actor, classScoped, role) {
		return nil, errForbidden("FORBIDDEN", "当前角色无权创建该类邀请码")
	}
	maxUses, ttl := invite.Limits(role, int(req.MaxUses), int(req.ExpiresInHours))
	q := sqlcdb.New(s.pool)
	for attempt := 0; attempt < 5; attempt++ {
		code, err := invite.Generate()
		if err != nil {
			return nil, errInternal("gen code", err)
		}
		inv, err := q.InsertInvite(ctx, sqlcdb.InsertInviteParams{
			Code: code, OrgID: orgID, ClassID: classID, Role: role, MaxUses: int32(maxUses),
			ExpiresAt: time.Now().Add(ttl), CreatedBy: uid,
		})
		if err == nil {
			return inviteProto(inv, time.Now()), nil
		}
		if !isUniqueViolation(err) {
			return nil, dbErr("insert invite", err)
		}
	}
	return nil, errInternal("gen code", errors.New("code collision"))
}

func (s *OrgServer) ListInvites(ctx context.Context, req *orgv1.ListInvitesRequest) (*orgv1.ListInvitesResponse, error) {
	q := sqlcdb.New(s.pool)
	var rows []sqlcdb.InviteCode
	if req.ClassId != "" {
		_, row, _, err := s.requireClass(ctx, req.ClassId, rbac.ClassManage, false)
		if err != nil {
			return nil, err
		}
		rows, err = q.ListInvitesByClass(ctx, pgUUID(row.ID))
		if err != nil {
			return nil, errInternal("list invites", err)
		}
	} else {
		uid, err := caller(ctx)
		if err != nil {
			return nil, err
		}
		orgID, err := parseID(req.OrgId, "org_id")
		if err != nil {
			return nil, err
		}
		_, actor, err := s.orgActor(ctx, uid, orgID)
		if err != nil {
			return nil, err
		}
		if !rbac.Allowed(actor, rbac.OrgManage) {
			return nil, errForbidden("FORBIDDEN", "仅组织管理员可查看组织级邀请码")
		}
		rows, err = q.ListOrgLevelInvites(ctx, orgID)
		if err != nil {
			return nil, errInternal("list invites", err)
		}
	}
	now := time.Now()
	out := &orgv1.ListInvitesResponse{Items: make([]*orgv1.Invite, 0, len(rows))}
	for _, r := range rows {
		out.Items = append(out.Items, inviteProto(r, now))
	}
	return out, nil
}

func (s *OrgServer) RevokeInvite(ctx context.Context, req *orgv1.RevokeInviteRequest) (*orgv1.Invite, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	id, err := parseID(req.InviteId, "invite_id")
	if err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	inv, err := q.GetInviteByID(ctx, id)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, errNotFound("邀请码不存在")
	}
	if err != nil {
		return nil, errInternal("get invite", err)
	}
	if inv.ClassID.Valid {
		_, actor, err := s.classActor(ctx, uid, uuid.UUID(inv.ClassID.Bytes))
		if err != nil {
			return nil, errNotFound("邀请码不存在")
		}
		if !rbac.CanIssueInvite(actor, true, inv.Role) {
			return nil, errForbidden("FORBIDDEN", "当前角色无权撤销该邀请码")
		}
	} else {
		_, actor, err := s.orgActor(ctx, uid, inv.OrgID)
		if err != nil {
			return nil, errNotFound("邀请码不存在")
		}
		if !rbac.CanIssueInvite(actor, false, inv.Role) {
			return nil, errForbidden("FORBIDDEN", "当前角色无权撤销该邀请码")
		}
	}
	inv, err = q.RevokeInvite(ctx, id)
	if err != nil {
		return nil, errInternal("revoke invite", err)
	}
	return inviteProto(inv, time.Now()), nil
}

func (s *OrgServer) PreviewInvite(ctx context.Context, req *orgv1.PreviewInviteRequest) (*orgv1.InvitePreview, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	inv, err := q.GetInviteByCode(ctx, invite.Normalize(req.Code))
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, errNotFound("INVITE_NOT_FOUND: 邀请码不存在")
	}
	if err != nil {
		return nil, errInternal("get invite", err)
	}
	tgt, err := q.GetInviteTarget(ctx, sqlcdb.GetInviteTargetParams{ClassID: inv.ClassID, OrgID: inv.OrgID})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, errNotFound("INVITE_NOT_FOUND: 邀请码不存在")
	}
	if err != nil {
		return nil, errInternal("get target", err)
	}
	out := &orgv1.InvitePreview{
		OrgName: tgt.OrgName, ClassName: tgt.ClassName, Role: inv.Role,
		Status:          invite.Code{ExpiresAt: inv.ExpiresAt, RevokedAt: revokedPtr(inv.RevokedAt), MaxUses: int(inv.MaxUses), UseCount: int(inv.UseCount)}.StatusAt(time.Now()),
		RequiresConsent: inv.ClassID.Valid && inv.Role == rbac.Student,
	}
	if out.RequiresConsent {
		out.SharedWithTeacher = sharedWithTeacher
	}
	if inv.ClassID.Valid {
		out.TeacherNicknames, err = q.ListClassTeacherNicknames(ctx, uuid.UUID(inv.ClassID.Bytes))
		if _, e := q.GetClassMember(ctx, sqlcdb.GetClassMemberParams{ClassID: uuid.UUID(inv.ClassID.Bytes), UserID: uid}); e == nil {
			out.AlreadyMember = true
		}
	} else {
		out.TeacherNicknames, err = q.ListOrgAdminNicknames(ctx, inv.OrgID)
		if _, e := q.GetOrgMemberRole(ctx, sqlcdb.GetOrgMemberRoleParams{OrgID: inv.OrgID, UserID: uid}); e == nil {
			out.AlreadyMember = true
		}
	}
	if err != nil {
		return nil, errInternal("list nicknames", err)
	}
	return out, nil
}

func (s *OrgServer) JoinByInvite(ctx context.Context, req *orgv1.JoinByInviteRequest) (*orgv1.JoinByInviteResponse, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, errInternal("begin", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)
	inv, err := tq.LockInviteByCode(ctx, invite.Normalize(req.Code))
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, errNotFound("INVITE_NOT_FOUND: 邀请码不存在")
	}
	if err != nil {
		return nil, errInternal("lock invite", err)
	}
	out := &orgv1.JoinByInviteResponse{OrgId: inv.OrgID.String(), Role: inv.Role}
	if inv.ClassID.Valid {
		out.ClassId = uuid.UUID(inv.ClassID.Bytes).String()
	}

	// 已是成员优先于状态检查，避免成员重复点击旧码得到误导性错误
	if inv.ClassID.Valid {
		if _, err := tq.GetClassMember(ctx, sqlcdb.GetClassMemberParams{ClassID: uuid.UUID(inv.ClassID.Bytes), UserID: uid}); err == nil {
			return nil, status409("ALREADY_MEMBER", "已在该班级中")
		}
	} else if _, err := tq.GetOrgMemberRole(ctx, sqlcdb.GetOrgMemberRoleParams{OrgID: inv.OrgID, UserID: uid}); err == nil {
		return nil, status409("ALREADY_MEMBER", "已在该组织中")
	}

	switch st := (invite.Code{ExpiresAt: inv.ExpiresAt, RevokedAt: revokedPtr(inv.RevokedAt), MaxUses: int(inv.MaxUses), UseCount: int(inv.UseCount)}).StatusAt(time.Now()); st {
	case invite.StatusExpired:
		return nil, errPrecond("INVITE_EXPIRED", "邀请码已过期")
	case invite.StatusRevoked:
		return nil, errPrecond("INVITE_REVOKED", "邀请码已被撤销")
	case invite.StatusExhausted:
		return nil, errPrecond("INVITE_EXHAUSTED", "邀请码已用完")
	}
	tgt, err := tq.GetInviteTarget(ctx, sqlcdb.GetInviteTargetParams{ClassID: inv.ClassID, OrgID: inv.OrgID})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, errNotFound("INVITE_NOT_FOUND: 邀请码不存在")
	}
	if err != nil {
		return nil, errInternal("get target", err)
	}
	if inv.ClassID.Valid && tgt.ClassArchived {
		return nil, errPrecond("CLASS_ARCHIVED", "班级已归档")
	}
	if tgt.OrgArchived {
		return nil, errPrecond("ORG_ARCHIVED", "组织已归档（只读）")
	}

	if inv.ClassID.Valid && inv.Role == rbac.Student {
		if !req.Consent {
			return nil, errBadRequest("CONSENT_REQUIRED: 加入班级需明确同意向老师共享学习统计")
		}
		classID := uuid.UUID(inv.ClassID.Bytes)
		if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))`, classID.String()); err != nil {
			return nil, errInternal("lock class", err)
		}
		if left, err := tq.GetClassDepartureAt(ctx, sqlcdb.GetClassDepartureAtParams{ClassID: classID, UserID: uid}); err == nil {
			if rem := cooldownRemaining(left, time.Now(), s.rejoinCooldown); rem > 0 {
				return nil, status409("REJOIN_COOLDOWN", fmt.Sprintf("退班后需等待冷却期才能重新加入 retry_after_s=%d", int64(math.Ceil(rem.Seconds()))))
			}
		}
		n, err := tq.CountClassStudents(ctx, classID)
		if err != nil {
			return nil, errInternal("count students", err)
		}
		if n >= maxClassStudents {
			return nil, errPrecond("CLASS_FULL", "班级人数已满")
		}
	}

	if err := tq.UpsertOrgMember(ctx, sqlcdb.UpsertOrgMemberParams{
		OrgID: inv.OrgID, UserID: uid, Role: inv.Role, Upgrade: inv.Role == rbac.Teacher,
	}); err != nil {
		return nil, dbErr("upsert org member", err)
	}
	if inv.ClassID.Valid {
		consentAt := pgtype.Timestamptz{}
		if inv.Role == rbac.Student {
			consentAt = pgtype.Timestamptz{Time: time.Now(), Valid: true}
		}
		if err := tq.InsertClassMember(ctx, sqlcdb.InsertClassMemberParams{
			ClassID: uuid.UUID(inv.ClassID.Bytes), OrgID: inv.OrgID, UserID: uid, Role: inv.Role,
			StatsConsentAt: consentAt, InviteID: pgUUID(inv.ID),
		}); err != nil {
			return nil, dbErr("insert class member", err)
		}
	}
	if err := tq.BumpInviteUse(ctx, inv.ID); err != nil {
		return nil, errInternal("bump use", err)
	}
	if err := tq.InsertRedemption(ctx, sqlcdb.InsertRedemptionParams{InviteID: inv.ID, UserID: uid}); err != nil {
		return nil, errInternal("redemption", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, errInternal("commit", err)
	}
	return out, nil
}
