package server

import (
	"context"
	"errors"
	"log"
	"strings"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/services/org/internal/rbac"
	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

const dispatchTimeout = 15 * time.Second

func scoreFields(sc pgtype.Float4) (bool, float64) {
	if !sc.Valid {
		return false, 0
	}
	return true, float64(sc.Float32)
}

func assignStudentProto(userID pgtype.UUID, nick, st, fail string, set pgtype.UUID, pst string, sc pgtype.Float4, fin pgtype.Timestamptz) *orgv1.AssignmentStudent {
	out := &orgv1.AssignmentStudent{Nickname: nick, Status: st, FailCode: fail, PracticeStatus: pst, FinishedAt: tsPg(fin)}
	if userID.Valid {
		out.UserId = uuid.UUID(userID.Bytes).String()
	}
	if set.Valid {
		out.PracticeSetId = uuid.UUID(set.Bytes).String()
	}
	out.HasScore, out.Score = scoreFields(sc)
	return out
}

func dueProto(due pgtype.Timestamptz) *timestamppb.Timestamp { return tsPg(due) }

func timeLimitOf(t pgtype.Int4) int32 {
	if t.Valid {
		return t.Int32
	}
	return 0
}

func assignmentTimeLimit(kind string, requested, paperSeconds int32) (int32, error) {
	if kind != "bank_paper" {
		return requested, nil
	}
	if paperSeconds <= 0 {
		return 0, errPrecond("CONTENT_UNAVAILABLE", "试卷时长不可用")
	}
	if requested > 0 && requested != paperSeconds {
		return 0, errBadRequest("bank_paper 使用试卷固定时长，time_limit_s 必须一致")
	}
	return paperSeconds, nil
}

// dispatch 为学生逐个创建 KP 练习集（以学生身份调用 practice-svc），把结果写入 assignment_students。
// 单个学生失败不影响其他人，失败原因记录在 fail_code 供教师查看并可重新派发。
func (s *OrgServer) dispatch(ctx context.Context, assignmentID uuid.UUID, kpID int64, perMistake int32, timeLimit *int32, students []uuid.UUID) error {
	if s.practice == nil {
		return status.Error(codes.FailedPrecondition, "UNAVAILABLE: 练习服务未配置")
	}
	q := sqlcdb.New(s.pool)
	var due pgtype.Timestamptz
	var offsets []int16
	if a, err := q.GetAssignmentCtx(ctx, assignmentID); err == nil {
		due, offsets = a.DueAt, a.ReminderOffsetsHours
	}
	var mu sync.Mutex
	var firstErr error
	gctx := context.WithoutCancel(ctx)
	var wg sync.WaitGroup
	sem := make(chan struct{}, maxAssignDispatch)
	for _, st := range students {
		sem <- struct{}{}
		wg.Add(1)
		go func() {
			defer func() { <-sem; wg.Done() }()
			cctx, cancel := context.WithTimeout(gctx, dispatchTimeout)
			defer cancel()
			setID, err := s.practice.CreateKPSet(cctx, st, kpID, perMistake, timeLimit)
			ok := false
			p := sqlcdb.UpsertAssignmentStudentParams{AssignmentID: assignmentID, UserID: pgUUID(st)}
			switch {
			case err == nil:
				if id, perr := uuid.Parse(setID); perr == nil {
					p.PracticeSetID = pgUUID(id)
				}
				p.Status = "ASSIGNED"
				ok = true
			default:
				p.Status = "FAILED"
				p.FailCode = pgtype.Text{String: failCodeOf(err), Valid: true}
			}
			if werr := q.UpsertAssignmentStudent(gctx, p); werr != nil {
				mu.Lock()
				if firstErr == nil {
					firstErr = werr
				}
				mu.Unlock()
				return
			}
			if ok {
				// 推送失败不影响派发结果；缺失由重新派发（claim 保证只推一次）补上
				if perr := s.emitAssigned(gctx, assignmentID, st); perr != nil {
					log.Printf("org reminders: assigned push %s/%s: %v", assignmentID, st, perr)
				}
				if due.Valid {
					s.scheduleDueSoon(gctx, assignmentID, due.Time, offsets, st)
				}
			}
		}()
	}
	wg.Wait()
	if firstErr != nil {
		return errInternal("save dispatch", firstErr)
	}
	return nil
}

func failCodeOf(err error) string {
	msg := status.Convert(err).Message()
	switch {
	case strings.Contains(msg, "COMPETITION_"):
		return "COMPETITION_NOT_AVAILABLE"
	case strings.Contains(msg, "BANK_CONTENT_UNAVAILABLE"):
		return "CONTENT_UNAVAILABLE"
	}
	switch status.Code(err) {
	case codes.FailedPrecondition:
		return "NO_SOURCE_MISTAKES"
	case codes.ResourceExhausted:
		return "QUOTA_EXCEEDED"
	}
	return "PRACTICE_ERROR"
}

func kpInt(id pgtype.Int8) int64 {
	if !id.Valid {
		return 0
	}
	return id.Int64
}

func textOf(v pgtype.Text) string {
	if !v.Valid {
		return ""
	}
	return v.String
}

func applyBankFields(out *orgv1.Assignment, kind string, paperID pgtype.UUID, revision pgtype.Int4, title pgtype.Text, review bool) {
	out.Kind = kind
	if paperID.Valid {
		out.BankPaperId = uuid.UUID(paperID.Bytes).String()
	}
	if revision.Valid {
		out.BankPaperRevision = revision.Int32
	}
	out.BankPaperTitle = textOf(title)
	out.AnswerReviewEnabled = review
}

func (s *OrgServer) CreateAssignment(ctx context.Context, req *orgv1.CreateAssignmentRequest) (*orgv1.Assignment, error) {
	uid, row, _, err := s.requireClass(ctx, req.ClassId, rbac.AssignManage, true)
	if err != nil {
		return nil, err
	}
	title, err := cleanName(req.Title, "title")
	if err != nil {
		return nil, err
	}
	per := req.PerMistake
	if per == 0 {
		per = 2
	}
	if per < 1 || per > 5 {
		return nil, errBadRequest("per_mistake 需为 1~5")
	}
	if req.TimeLimitS < 0 || req.TimeLimitS > 86400 {
		return nil, errBadRequest("time_limit_s 不合法")
	}
	var due pgtype.Timestamptz
	if req.DueAt != nil {
		t := req.DueAt.AsTime()
		if !t.After(time.Now()) {
			return nil, errBadRequest("due_at 必须晚于当前时间")
		}
		due = pgtype.Timestamptz{Time: t, Valid: true}
	}
	q := sqlcdb.New(s.pool)
	kind := req.Kind
	if kind == "" {
		kind = "kp_variant"
	}
	var kpID pgtype.Int8
	var paperID pgtype.UUID
	var paperRev pgtype.Int4
	var paperTitle pgtype.Text
	var paperSeconds int32
	switch kind {
	case "kp_variant":
		if _, err := q.GetKpName(ctx, req.KpId); errors.Is(err, pgx.ErrNoRows) {
			return nil, errBadRequest("kp_id 不存在")
		} else if err != nil {
			return nil, errInternal("get kp", err)
		}
		kpID = pgtype.Int8{Int64: req.KpId, Valid: true}
	case "bank_paper":
		paper, perr := uuid.Parse(req.BankPaperId)
		if perr != nil || req.BankPaperRevision < 1 {
			return nil, errBadRequest("bank_paper_id 与 bank_paper_revision 必填")
		}
		if s.practice == nil {
			return nil, status.Error(codes.FailedPrecondition, "UNAVAILABLE: 练习服务未配置")
		}
		desc, err := s.practice.DescribeBankPaper(ctx, uid, paper, req.BankPaperRevision)
		if err != nil {
			return nil, err
		}
		paperID = pgtype.UUID{Bytes: paper, Valid: true}
		paperRev = pgtype.Int4{Int32: req.BankPaperRevision, Valid: true}
		paperTitle = pgtype.Text{String: desc.Title, Valid: desc.Title != ""}
		paperSeconds = desc.DurationSeconds
	default:
		return nil, errBadRequest("kind 必须是 kp_variant 或 bank_paper")
	}
	classStudents, err := q.ListClassStudentIDs(ctx, row.ID)
	if err != nil {
		return nil, errInternal("list students", err)
	}
	targets := classStudents
	if len(req.StudentIds) > 0 {
		in := make(map[uuid.UUID]bool, len(classStudents))
		for _, id := range classStudents {
			in[id] = true
		}
		targets = targets[:0:0]
		seen := map[uuid.UUID]bool{}
		for _, raw := range req.StudentIds {
			id, err := parseID(raw, "student_ids")
			if err != nil {
				return nil, err
			}
			if !in[id] {
				return nil, errBadRequest("student_ids 含非本班学生")
			}
			if !seen[id] {
				seen[id] = true
				targets = append(targets, id)
			}
		}
	}
	if len(targets) == 0 {
		return nil, errPrecond("NO_STUDENTS", "班级内没有可布置作业的学生")
	}
	limit, err := assignmentTimeLimit(kind, req.TimeLimitS, paperSeconds)
	if err != nil {
		return nil, err
	}
	var tl pgtype.Int4
	var tlp *int32
	if limit > 0 {
		tl = pgtype.Int4{Int32: limit, Valid: true}
		tlp = &limit
	}
	offsets := []int16{defaultOffsetHrs}
	if req.SetReminderOffsets {
		if offsets, err = normalizeOffsets(req.ReminderOffsetsHours); err != nil {
			return nil, err
		}
		if len(offsets) > 0 && !due.Valid {
			return nil, errBadRequest("设置 reminder_offsets_hours 需要同时提供 due_at")
		}
	}
	a, err := q.InsertAssignment(ctx, sqlcdb.InsertAssignmentParams{
		ClassID: row.ID, OrgID: row.OrgID, Title: title, KpID: kpID, PerMistake: int16(per),
		TimeLimitS: tl, DueAt: due, CreatedBy: uid, ReminderOffsetsHours: offsets,
		Kind: kind, BankPaperID: paperID, BankPaperRevision: paperRev, BankPaperTitle: paperTitle,
		AnswerReviewEnabled: req.AnswerReviewEnabled,
	})
	if err != nil {
		return nil, dbErr("insert assignment", err)
	}
	if kind == "bank_paper" {
		err = s.dispatchBank(ctx, a.ID, paperID, req.BankPaperRevision, tlp, targets)
	} else {
		err = s.dispatch(ctx, a.ID, req.KpId, per, tlp, targets)
	}
	if err != nil {
		return nil, err
	}
	if due.Valid {
		s.scheduleSummary(ctx, a.ID, due.Time)
	}
	return s.assignmentView(ctx, a.ID, true, uuid.Nil, "", row.Name)
}

// assignmentView 教师视角（teacher=true）含进度与全员明细；学生视角仅本人一行。
func (s *OrgServer) assignmentView(ctx context.Context, id uuid.UUID, teacher bool, me uuid.UUID, kpName, className string) (*orgv1.Assignment, error) {
	q := sqlcdb.New(s.pool)
	a, err := q.GetAssignmentCtx(ctx, id)
	if err != nil {
		return nil, errInternal("get assignment", err)
	}
	out := &orgv1.Assignment{
		Id: a.ID.String(), ClassId: a.ClassID.String(), Title: a.Title, KpId: kpInt(a.KpID), KpName: textOf(a.KpName),
		PerMistake: int32(a.PerMistake), TimeLimitS: timeLimitOf(a.TimeLimitS), DueAt: dueProto(a.DueAt),
		CreatedAt: timestamppb.New(a.CreatedAt), ClassName: a.ClassName, Withdrawn: a.WithdrawnAt.Valid,
	}
	applyBankFields(out, a.Kind, a.BankPaperID, a.BankPaperRevision, a.BankPaperTitle, a.AnswerReviewEnabled)
	if a.Kind == "bank_paper" && a.BankPaperID.Valid && s.practice != nil {
		actorID := me
		if actorID == uuid.Nil {
			actorID = a.CreatedBy
		}
		if desc, derr := s.practice.DescribeBankPaper(ctx, actorID, uuid.UUID(a.BankPaperID.Bytes), a.BankPaperRevision.Int32); derr == nil {
			out.MaxTotal = desc.TotalScore
		}
	}
	if teacher {
		out.ReminderOffsetsHours = offsetsProto(a.ReminderOffsetsHours)
		p, err := q.GetAssignmentProgress(ctx, id)
		if err != nil {
			return nil, errInternal("progress", err)
		}
		out.Progress = progressProto(p.Total, p.Assigned, p.Failed, p.InProgress, p.Finished, p.Scored, p.AvgScore)
		rows, err := q.ListAssignmentStudents(ctx, id)
		if err != nil {
			return nil, errInternal("list assignment students", err)
		}
		for _, r := range rows {
			uid, nick, set := r.UserID, r.Nickname, r.PracticeSetID
			if r.Suspended { // 账号注销冷静期内：对教师等同匿名，恢复后自动还原
				uid, nick, set = pgtype.UUID{}, "", pgtype.UUID{}
			}
			out.Students = append(out.Students, assignStudentProto(uid, nick, r.Status, r.FailCode, set, r.PracticeStatus, r.Score, r.FinishedAt))
		}
		return out, nil
	}
	r, err := q.GetMyAssignmentStudent(ctx, sqlcdb.GetMyAssignmentStudentParams{AssignmentID: id, UserID: pgUUID(me)})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, errNotFound("作业不存在")
	}
	if err != nil {
		return nil, errInternal("get my row", err)
	}
	mine := assignStudentProto(r.UserID, r.Nickname, r.Status, r.FailCode, r.PracticeSetID, r.PracticeStatus, r.Score, r.FinishedAt)
	mine.AnswerShared = r.AnswerShared
	out.Students = []*orgv1.AssignmentStudent{mine}
	return out, nil
}

func progressProto(total, assigned, failed, inProgress, finished, scored int32, avg float64) *orgv1.AssignmentProgress {
	return &orgv1.AssignmentProgress{Total: total, Assigned: assigned, Failed: failed, InProgress: inProgress,
		Finished: finished, Scored: scored, AvgScore: avg}
}

func (s *OrgServer) ListAssignments(ctx context.Context, req *orgv1.ListAssignmentsRequest) (*orgv1.ListAssignmentsResponse, error) {
	uid, row, actor, err := s.requireClass(ctx, req.ClassId, rbac.AssignViewOwn, false)
	if err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	out := &orgv1.ListAssignmentsResponse{}
	if rbac.Allowed(actor, rbac.AssignManage) {
		rows, err := q.ListAssignmentsByClass(ctx, row.ID)
		if err != nil {
			return nil, errInternal("list assignments", err)
		}
		for _, r := range rows {
			item := &orgv1.Assignment{
				Id: r.ID.String(), ClassId: r.ClassID.String(), Title: r.Title, KpId: kpInt(r.KpID), KpName: textOf(r.KpName),
				PerMistake: int32(r.PerMistake), TimeLimitS: timeLimitOf(r.TimeLimitS), DueAt: dueProto(r.DueAt),
				CreatedAt: timestamppb.New(r.CreatedAt), ClassName: r.ClassName, Withdrawn: r.WithdrawnAt.Valid,
				Progress:             progressProto(r.Total, r.Assigned, r.Failed, r.InProgress, r.Finished, r.Scored, r.AvgScore),
				ReminderOffsetsHours: offsetsProto(r.ReminderOffsetsHours),
			}
			applyBankFields(item, r.Kind, r.BankPaperID, r.BankPaperRevision, r.BankPaperTitle, r.AnswerReviewEnabled)
			out.Items = append(out.Items, item)
		}
		return out, nil
	}
	// 学生：仅本班中自己的作业行
	mine, err := q.ListMyAssignmentRows(ctx, pgUUID(uid))
	if err != nil {
		return nil, errInternal("list my assignments", err)
	}
	for _, r := range mine {
		if r.ClassID == row.ID {
			out.Items = append(out.Items, myAssignmentProto(r))
		}
	}
	return out, nil
}

func myAssignmentProto(r sqlcdb.ListMyAssignmentRowsRow) *orgv1.Assignment {
	student := assignStudentProto(pgUUID(uuid.Nil), "", r.Status, r.FailCode, r.PracticeSetID, r.PracticeStatus, r.Score, r.FinishedAt)
	student.AnswerShared = r.AnswerShared
	out := &orgv1.Assignment{
		Id: r.ID.String(), ClassId: r.ClassID.String(), Title: r.Title, KpId: kpInt(r.KpID), KpName: textOf(r.KpName),
		PerMistake: int32(r.PerMistake), TimeLimitS: timeLimitOf(r.TimeLimitS), DueAt: dueProto(r.DueAt),
		CreatedAt: timestamppb.New(r.CreatedAt), ClassName: r.ClassName,
		Students: []*orgv1.AssignmentStudent{student},
	}
	applyBankFields(out, r.Kind, r.BankPaperID, r.BankPaperRevision, r.BankPaperTitle, r.AnswerReviewEnabled)
	return out
}

func (s *OrgServer) ListMyAssignments(ctx context.Context, _ *orgv1.ListMyAssignmentsRequest) (*orgv1.ListMyAssignmentsResponse, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	rows, err := sqlcdb.New(s.pool).ListMyAssignmentRows(ctx, pgUUID(uid))
	if err != nil {
		return nil, errInternal("list my assignments", err)
	}
	out := &orgv1.ListMyAssignmentsResponse{Items: make([]*orgv1.Assignment, 0, len(rows))}
	for _, r := range rows {
		a := myAssignmentProto(r)
		a.Students[0].UserId = uid.String()
		out.Items = append(out.Items, a)
	}
	return out, nil
}

// assignmentActor 解析作业所属班级并鉴权；非班级成员 NOT_FOUND。
func (s *OrgServer) assignmentActor(ctx context.Context, assignmentID string) (uuid.UUID, uuid.UUID, sqlcdb.GetClassCtxRow, rbac.Actor, error) {
	uid, err := caller(ctx)
	if err != nil {
		return uuid.Nil, uuid.Nil, sqlcdb.GetClassCtxRow{}, rbac.Actor{}, err
	}
	id, err := parseID(assignmentID, "assignment_id")
	if err != nil {
		return uid, id, sqlcdb.GetClassCtxRow{}, rbac.Actor{}, err
	}
	a, err := sqlcdb.New(s.pool).GetAssignmentCtx(ctx, id)
	if errors.Is(err, pgx.ErrNoRows) {
		return uid, id, sqlcdb.GetClassCtxRow{}, rbac.Actor{}, errNotFound("作业不存在")
	}
	if err != nil {
		return uid, id, sqlcdb.GetClassCtxRow{}, rbac.Actor{}, errInternal("get assignment", err)
	}
	row, actor, err := s.classActor(ctx, uid, a.ClassID)
	if err != nil {
		return uid, id, row, actor, errNotFound("作业不存在")
	}
	return uid, id, row, actor, nil
}

func (s *OrgServer) GetAssignment(ctx context.Context, req *orgv1.GetAssignmentRequest) (*orgv1.Assignment, error) {
	uid, id, _, actor, err := s.assignmentActor(ctx, req.AssignmentId)
	if err != nil {
		return nil, err
	}
	if !rbac.Allowed(actor, rbac.AssignViewOwn) {
		return nil, errNotFound("作业不存在")
	}
	return s.assignmentView(ctx, id, rbac.Allowed(actor, rbac.AssignManage), uid, "", "")
}

func (s *OrgServer) RedispatchAssignment(ctx context.Context, req *orgv1.RedispatchAssignmentRequest) (*orgv1.Assignment, error) {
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
	q := sqlcdb.New(s.pool)
	a, err := q.GetAssignmentCtx(ctx, id)
	if err != nil {
		return nil, errInternal("get assignment", err)
	}
	if a.WithdrawnAt.Valid {
		return nil, status409("ASSIGNMENT_WITHDRAWN", "作业已撤回")
	}
	targets, err := q.ListDispatchTargets(ctx, sqlcdb.ListDispatchTargetsParams{ClassID: row.ID, AssignmentID: id})
	if err != nil {
		return nil, errInternal("list targets", err)
	}
	if len(targets) > 0 {
		var tl *int32
		if a.TimeLimitS.Valid {
			v := a.TimeLimitS.Int32
			tl = &v
		}
		var derr error
		if a.Kind == "bank_paper" {
			derr = s.dispatchBank(ctx, id, a.BankPaperID, a.BankPaperRevision.Int32, tl, targets)
		} else {
			derr = s.dispatch(ctx, id, kpInt(a.KpID), int32(a.PerMistake), tl, targets)
		}
		if derr != nil {
			return nil, derr
		}
	}
	return s.assignmentView(ctx, id, true, uuid.Nil, "", "")
}

// WithdrawAssignment 撤回作业：之后不再发提醒/汇总，学生列表不再展示，不可重新派发（教师仍可查看进度）。
func (s *OrgServer) WithdrawAssignment(ctx context.Context, req *orgv1.WithdrawAssignmentRequest) (*orgv1.Assignment, error) {
	_, id, _, actor, err := s.assignmentActor(ctx, req.AssignmentId)
	if err != nil {
		return nil, err
	}
	if !rbac.Allowed(actor, rbac.AssignManage) {
		return nil, errForbidden("FORBIDDEN", "当前角色无权操作作业")
	}
	if err := sqlcdb.New(s.pool).WithdrawAssignment(ctx, id); err != nil {
		return nil, errInternal("withdraw assignment", err)
	}
	return s.assignmentView(ctx, id, true, uuid.Nil, "", "")
}
