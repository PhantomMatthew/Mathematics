package server

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/protobuf/types/known/timestamppb"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/services/org/internal/rbac"
	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

// classActor 解析调用者对班级的角色。没有 ClassView 权限（非班级成员且非本组织管理员）
// 一律 NOT_FOUND，包括「同组织但不在该班」的老师/学生。
func (s *OrgServer) classActor(ctx context.Context, uid, classID uuid.UUID) (sqlcdb.GetClassCtxRow, rbac.Actor, error) {
	row, err := sqlcdb.New(s.pool).GetClassCtx(ctx, sqlcdb.GetClassCtxParams{ID: classID, UserID: uid})
	if errors.Is(err, pgx.ErrNoRows) {
		return row, rbac.Actor{}, errNotFound("班级不存在")
	}
	if err != nil {
		return row, rbac.Actor{}, errInternal("get class", err)
	}
	actor := rbac.Actor{OrgRole: row.OrgRole, ClassRole: row.ClassRole}
	if !rbac.Allowed(actor, rbac.ClassView) {
		return row, actor, errNotFound("班级不存在")
	}
	return row, actor, nil
}

// requireClass 取班级并要求 act 权限；writable 时拒绝已归档班级。
func (s *OrgServer) requireClass(ctx context.Context, classID string, act rbac.Action, writable bool) (uuid.UUID, sqlcdb.GetClassCtxRow, rbac.Actor, error) {
	uid, err := caller(ctx)
	if err != nil {
		return uuid.Nil, sqlcdb.GetClassCtxRow{}, rbac.Actor{}, err
	}
	cid, err := parseID(classID, "class_id")
	if err != nil {
		return uid, sqlcdb.GetClassCtxRow{}, rbac.Actor{}, err
	}
	row, actor, err := s.classActor(ctx, uid, cid)
	if err != nil {
		return uid, row, actor, err
	}
	if !rbac.Allowed(actor, act) {
		return uid, row, actor, errForbidden("FORBIDDEN", "当前角色无权执行该操作")
	}
	if writable && row.ArchivedAt.Valid {
		return uid, row, actor, errPrecond("CLASS_ARCHIVED", "班级已归档")
	}
	return uid, row, actor, nil
}

func classProto(id, orgID uuid.UUID, orgName, name string, grade, subject pgtype.Int2, allowDetail bool,
	myRole string, archived pgtype.Timestamptz, students, teachers int32, created time.Time, showCounts bool) *orgv1.Class {
	c := &orgv1.Class{
		Id: id.String(), OrgId: orgID.String(), OrgName: orgName, Name: name,
		Grade: int32(grade.Int16), SubjectId: int32(subject.Int16),
		AllowMistakeDetail: allowDetail, MyRole: myRole, Archived: archived.Valid,
		CreatedAt: timestamppb.New(created),
	}
	if showCounts {
		c.StudentCount, c.TeacherCount = students, teachers
	}
	return c
}

func withMine(c *orgv1.Class, share bool, consent pgtype.Timestamptz) *orgv1.Class {
	c.MyShareMistakeDetail = share
	if consent.Valid {
		c.MyStatsConsentAt = timestamppb.New(consent.Time)
	}
	return c
}

func (s *OrgServer) CreateClass(ctx context.Context, req *orgv1.CreateClassRequest) (*orgv1.Class, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	orgID, err := parseID(req.OrgId, "org_id")
	if err != nil {
		return nil, err
	}
	org, actor, err := s.orgActor(ctx, uid, orgID)
	if err != nil {
		return nil, err
	}
	if !rbac.Allowed(actor, rbac.ClassCreate) {
		return nil, errForbidden("FORBIDDEN", "仅组织管理员或教师可创建班级")
	}
	if org.Archived {
		return nil, errPrecond("ORG_ARCHIVED", "组织已归档（只读）")
	}
	name, err := cleanName(req.Name, "name")
	if err != nil {
		return nil, err
	}
	if req.Grade < 0 || req.Grade > 12 {
		return nil, errBadRequest("grade 需为 0~12")
	}
	if req.SubjectId < 0 {
		return nil, errBadRequest("subject_id 不合法")
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, errInternal("begin", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)
	var n int
	if err := tx.QueryRow(ctx, `SELECT count(*) FROM classes WHERE org_id = $1 AND archived_at IS NULL`, orgID).Scan(&n); err != nil {
		return nil, errInternal("count classes", err)
	}
	if n >= maxClassesPerOrg {
		return nil, errPrecond("CLASS_LIMIT", "组织内班级数已达上限")
	}
	cls, err := tq.InsertClass(ctx, sqlcdb.InsertClassParams{
		OrgID: orgID, Name: name, CreatedBy: uid,
		Grade:     pgtype.Int2{Int16: int16(req.Grade), Valid: req.Grade > 0},
		SubjectID: pgtype.Int2{Int16: int16(req.SubjectId), Valid: req.SubjectId > 0},
	})
	if err != nil {
		return nil, dbErr("insert class", err)
	}
	if err := tq.InsertClassMember(ctx, sqlcdb.InsertClassMemberParams{
		ClassID: cls.ID, OrgID: orgID, UserID: uid, Role: rbac.Teacher,
	}); err != nil {
		return nil, dbErr("insert class teacher", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, errInternal("commit", err)
	}
	return classProto(cls.ID, orgID, org.Name, cls.Name, cls.Grade, cls.SubjectID, cls.AllowMistakeDetail,
		rbac.Teacher, cls.ArchivedAt, 0, 1, cls.CreatedAt, true), nil
}

func (s *OrgServer) ListOrgClasses(ctx context.Context, req *orgv1.ListOrgClassesRequest) (*orgv1.ListClassesResponse, error) {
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
	rows, err := sqlcdb.New(s.pool).ListClassesByOrg(ctx, sqlcdb.ListClassesByOrgParams{
		UserID: uid, OrgID: orgID, IsAdmin: actor.OrgRole == rbac.OrgAdmin, IncludeArchived: req.IncludeArchived,
	})
	if err != nil {
		return nil, errInternal("list classes", err)
	}
	out := &orgv1.ListClassesResponse{Items: make([]*orgv1.Class, 0, len(rows))}
	for _, r := range rows {
		manage := actor.OrgRole == rbac.OrgAdmin || r.ClassRole == rbac.Teacher
		out.Items = append(out.Items, withMine(classProto(r.ID, r.OrgID, r.OrgName, r.Name, r.Grade, r.SubjectID,
			r.AllowMistakeDetail, r.ClassRole, r.ArchivedAt, r.StudentCount, r.TeacherCount, r.CreatedAt, manage),
			r.MyShareMistakeDetail, r.MyStatsConsentAt))
	}
	return out, nil
}

func (s *OrgServer) ListMyClasses(ctx context.Context, _ *orgv1.ListMyClassesRequest) (*orgv1.ListClassesResponse, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	rows, err := sqlcdb.New(s.pool).ListMyClasses(ctx, uid)
	if err != nil {
		return nil, errInternal("list my classes", err)
	}
	out := &orgv1.ListClassesResponse{Items: make([]*orgv1.Class, 0, len(rows))}
	for _, r := range rows {
		out.Items = append(out.Items, withMine(classProto(r.ID, r.OrgID, r.OrgName, r.Name, r.Grade, r.SubjectID,
			r.AllowMistakeDetail, r.ClassRole, r.ArchivedAt, r.StudentCount, r.TeacherCount, r.CreatedAt,
			r.ClassRole == rbac.Teacher), r.MyShareMistakeDetail, r.MyStatsConsentAt))
	}
	return out, nil
}

func (s *OrgServer) classView(ctx context.Context, row sqlcdb.GetClassCtxRow, actor rbac.Actor) (*orgv1.Class, error) {
	var students, teachers int32
	manage := rbac.Allowed(actor, rbac.ClassManage)
	if manage {
		members, err := sqlcdb.New(s.pool).ListClassMembers(ctx, sqlcdb.ListClassMembersParams{ClassID: row.ID})
		if err != nil {
			return nil, errInternal("count members", err)
		}
		for _, m := range members {
			if m.Role == rbac.Student {
				students++
			} else {
				teachers++
			}
		}
	}
	return withMine(classProto(row.ID, row.OrgID, row.OrgName, row.Name, row.Grade, row.SubjectID, row.AllowMistakeDetail,
		row.ClassRole, row.ArchivedAt, students, teachers, row.CreatedAt, manage),
		row.MyShareMistakeDetail, row.MyStatsConsentAt), nil
}

func (s *OrgServer) GetClass(ctx context.Context, req *orgv1.GetClassRequest) (*orgv1.Class, error) {
	_, row, actor, err := s.requireClass(ctx, req.ClassId, rbac.ClassView, false)
	if err != nil {
		return nil, err
	}
	return s.classView(ctx, row, actor)
}

func (s *OrgServer) UpdateClass(ctx context.Context, req *orgv1.UpdateClassRequest) (*orgv1.Class, error) {
	_, row, actor, err := s.requireClass(ctx, req.ClassId, rbac.ClassManage, true)
	if err != nil {
		return nil, err
	}
	p := sqlcdb.UpdateClassParams{ID: row.ID}
	if req.Name != nil {
		name, err := cleanName(*req.Name, "name")
		if err != nil {
			return nil, err
		}
		p.Name = pgtype.Text{String: name, Valid: true}
		row.Name = name
	}
	if req.Grade != nil {
		if *req.Grade < 1 || *req.Grade > 12 {
			return nil, errBadRequest("grade 需为 1~12")
		}
		p.Grade = pgtype.Int2{Int16: int16(*req.Grade), Valid: true}
		row.Grade = p.Grade
	}
	if req.AllowMistakeDetail != nil {
		p.AllowMistakeDetail = pgtype.Bool{Bool: *req.AllowMistakeDetail, Valid: true}
		row.AllowMistakeDetail = *req.AllowMistakeDetail
	}
	if err := sqlcdb.New(s.pool).UpdateClass(ctx, p); err != nil {
		return nil, errInternal("update class", err)
	}
	return s.classView(ctx, row, actor)
}

func (s *OrgServer) ArchiveClass(ctx context.Context, req *orgv1.ArchiveClassRequest) (*orgv1.Class, error) {
	_, row, actor, err := s.requireClass(ctx, req.ClassId, rbac.ClassManage, false)
	if err != nil {
		return nil, err
	}
	if err := sqlcdb.New(s.pool).ArchiveClass(ctx, row.ID); err != nil {
		return nil, errInternal("archive class", err)
	}
	row.ArchivedAt = pgtype.Timestamptz{Time: time.Now(), Valid: true}
	return s.classView(ctx, row, actor)
}

func memberProto(m sqlcdb.ListClassMembersRow) *orgv1.ClassMember {
	return &orgv1.ClassMember{
		UserId: m.UserID.String(), Nickname: m.Nickname, Grade: int32(m.Grade), Role: m.Role,
		JoinedAt: timestamppb.New(m.JoinedAt), StatsConsentAt: tsPg(m.StatsConsentAt),
		ShareMistakeDetail: m.ShareMistakeDetail,
	}
}

func (s *OrgServer) ListClassMembers(ctx context.Context, req *orgv1.ListClassMembersRequest) (*orgv1.ListClassMembersResponse, error) {
	_, row, _, err := s.requireClass(ctx, req.ClassId, rbac.ClassMembers, false)
	if err != nil {
		return nil, err
	}
	role := strings.ToUpper(req.Role)
	if role != "" && role != rbac.Teacher && role != rbac.Student {
		return nil, errBadRequest("role 必须是 TEACHER/STUDENT")
	}
	rows, err := sqlcdb.New(s.pool).ListClassMembers(ctx, sqlcdb.ListClassMembersParams{ClassID: row.ID, Role: role})
	if err != nil {
		return nil, errInternal("list members", err)
	}
	out := &orgv1.ListClassMembersResponse{Items: make([]*orgv1.ClassMember, 0, len(rows))}
	for _, m := range rows {
		out.Items = append(out.Items, memberProto(m))
	}
	return out, nil
}

func (s *OrgServer) RemoveClassMember(ctx context.Context, req *orgv1.RemoveClassMemberRequest) (*orgv1.Empty, error) {
	uid, row, actor, err := s.requireClass(ctx, req.ClassId, rbac.ClassView, false)
	if err != nil {
		return nil, err
	}
	target, err := parseID(req.UserId, "user_id")
	if err != nil {
		return nil, err
	}
	self := target == uid
	q := sqlcdb.New(s.pool)
	m, err := q.GetClassMember(ctx, sqlcdb.GetClassMemberParams{ClassID: row.ID, UserID: target})
	if errors.Is(err, pgx.ErrNoRows) {
		// 无权管理时不暴露他人是否在班
		if !self && !rbac.Allowed(actor, rbac.ClassManage) {
			return nil, errForbidden("FORBIDDEN", "当前角色无权执行该操作")
		}
		return nil, errNotFound("成员不存在")
	}
	if err != nil {
		return nil, errInternal("get member", err)
	}
	if !rbac.CanRemoveClassMember(actor, self, m.Role) {
		return nil, errForbidden("FORBIDDEN", "当前角色无权移除该成员")
	}
	if err := s.removeFromClass(ctx, row.ID, target); err != nil {
		return nil, err
	}
	return &orgv1.Empty{}, nil
}

func (s *OrgServer) LeaveClass(ctx context.Context, req *orgv1.LeaveClassRequest) (*orgv1.Empty, error) {
	uid, row, _, err := s.requireClass(ctx, req.ClassId, rbac.ClassLeave, false)
	if err != nil {
		return nil, err
	}
	if err := s.removeFromClass(ctx, row.ID, uid); err != nil {
		return nil, err
	}
	return &orgv1.Empty{}, nil
}

// removeFromClass 退班 / 被移出：删成员行（= 撤销统计共享与错题明细同意），
// 并匿名化其作业记录（去 user_id / practice_set_id，仅保留完成状态计数）。
func (s *OrgServer) removeFromClass(ctx context.Context, classID, user uuid.UUID) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return errInternal("begin", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)
	if m, err := tq.GetClassMember(ctx, sqlcdb.GetClassMemberParams{ClassID: classID, UserID: user}); err == nil && m.Role == rbac.Student {
		if err := tq.RecordClassDeparture(ctx, sqlcdb.RecordClassDepartureParams{ClassID: classID, UserID: user}); err != nil {
			return errInternal("record departure", err)
		}
	}
	if err := tq.AnonymizeAssignmentsInClass(ctx, sqlcdb.AnonymizeAssignmentsInClassParams{ClassID: classID, UserID: pgUUID(user)}); err != nil {
		return errInternal("anonymize assignments", err)
	}
	if _, err := tq.DeleteClassMember(ctx, sqlcdb.DeleteClassMemberParams{ClassID: classID, UserID: user}); err != nil {
		return errInternal("delete member", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return errInternal("commit", err)
	}
	return nil
}

func (s *OrgServer) SetMyDetailConsent(ctx context.Context, req *orgv1.SetMyDetailConsentRequest) (*orgv1.ClassMember, error) {
	uid, row, actor, err := s.requireClass(ctx, req.ClassId, rbac.AssignViewOwn, false)
	if err != nil {
		return nil, err
	}
	if actor.ClassRole != rbac.Student {
		return nil, errForbidden("FORBIDDEN", "仅学生可设置错题内容共享")
	}
	q := sqlcdb.New(s.pool)
	if _, err := q.SetMemberDetailConsent(ctx, sqlcdb.SetMemberDetailConsentParams{
		ClassID: row.ID, UserID: uid, ShareMistakeDetail: req.ShareMistakeDetail,
	}); err != nil {
		return nil, errInternal("set consent", err)
	}
	m, err := q.GetClassMember(ctx, sqlcdb.GetClassMemberParams{ClassID: row.ID, UserID: uid})
	if err != nil {
		return nil, errInternal("get member", err)
	}
	return memberProto(sqlcdb.ListClassMembersRow(m)), nil
}
