package server

import (
	"context"
	"errors"
	"log"
	"sync"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/services/org/internal/rbac"
	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

func (s *OrgServer) dispatchBank(ctx context.Context, assignmentID uuid.UUID, paper pgtype.UUID, revision int32, timeLimit *int32, students []uuid.UUID) error {
	if s.practice == nil {
		return status.Error(codes.FailedPrecondition, "UNAVAILABLE: 练习服务未配置")
	}
	if !paper.Valid {
		return errBadRequest("bank_paper_id 必填")
	}
	paperID := uuid.UUID(paper.Bytes)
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
			requestID := uuid.NewSHA1(assignmentID, []byte(st.String()))
			setID, err := s.practice.CreateBankSet(cctx, st, paperID, revision, requestID, timeLimit)
			p := sqlcdb.UpsertAssignmentStudentParams{AssignmentID: assignmentID, UserID: pgUUID(st)}
			ok := false
			if err == nil {
				if id, perr := uuid.Parse(setID); perr == nil {
					p.PracticeSetID = pgUUID(id)
				}
				p.Status = "ASSIGNED"
				ok = true
			} else {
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

func (s *OrgServer) SetAssignmentAnswerShare(ctx context.Context, req *orgv1.SetAssignmentAnswerShareRequest) (*orgv1.Assignment, error) {
	uid, id, _, actor, err := s.assignmentActor(ctx, req.AssignmentId)
	if err != nil {
		return nil, err
	}
	if !rbac.Allowed(actor, rbac.AssignViewOwn) {
		return nil, errNotFound("作业不存在")
	}
	n, err := sqlcdb.New(s.pool).SetAssignmentAnswerShare(ctx, sqlcdb.SetAssignmentAnswerShareParams{
		Shared: req.Shared, AssignmentID: id, UserID: pgUUID(uid),
	})
	if err != nil {
		return nil, errInternal("set answer share", err)
	}
	if n == 0 {
		return nil, errNotFound("作业不存在")
	}
	return s.assignmentView(ctx, id, false, uid, "", "")
}

func (s *OrgServer) ListAssignmentAnswers(ctx context.Context, req *orgv1.ListAssignmentAnswersRequest) (*practicev1.GetResultResponse, error) {
	_, _, student, setID, err := s.sharedAnswerSet(ctx, req.AssignmentId, req.StudentId)
	if err != nil {
		return nil, err
	}
	if s.practice == nil {
		return nil, status.Error(codes.FailedPrecondition, "UNAVAILABLE: 练习服务未配置")
	}
	return s.practice.GetStudentResult(ctx, student, setID)
}

func (s *OrgServer) ReviewAssignmentAnswer(ctx context.Context, req *orgv1.ReviewAssignmentAnswerRequest) (*practicev1.ReviewAttemptResponse, error) {
	uid, _, student, setID, err := s.sharedAnswerSet(ctx, req.AssignmentId, req.StudentId)
	if err != nil {
		return nil, err
	}
	attemptID, err := parseID(req.AttemptId, "attempt_id")
	if err != nil {
		return nil, err
	}
	if s.practice == nil {
		return nil, status.Error(codes.FailedPrecondition, "UNAVAILABLE: 练习服务未配置")
	}
	return s.practice.ReviewAttempt(ctx, uid, student, setID, attemptID, req.ScoreRatio, req.Comment, req.ExpectedVersion)
}

func (s *OrgServer) sharedAnswerSet(ctx context.Context, assignmentID, studentID string) (uuid.UUID, uuid.UUID, uuid.UUID, uuid.UUID, error) {
	uid, id, _, actor, err := s.assignmentActor(ctx, assignmentID)
	if err != nil {
		return uuid.Nil, uuid.Nil, uuid.Nil, uuid.Nil, err
	}
	if !rbac.Allowed(actor, rbac.AnswerReview) {
		return uuid.Nil, id, uuid.Nil, uuid.Nil, errForbidden("FORBIDDEN", "当前角色无权查看作答")
	}
	student, err := parseID(studentID, "student_id")
	if err != nil {
		return uid, id, uuid.Nil, uuid.Nil, err
	}
	row, err := sqlcdb.New(s.pool).GetAssignmentAnswerShare(ctx, sqlcdb.GetAssignmentAnswerShareParams{
		AssignmentID: id, UserID: pgUUID(student),
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return uid, id, student, uuid.Nil, errNotFound("作业不存在")
	}
	if err != nil {
		return uid, id, student, uuid.Nil, errInternal("answer share", err)
	}
	if !row.AnswerReviewEnabled || !row.AnswerShareConsentAt.Valid {
		return uid, id, student, uuid.Nil, errPrecond("ASSIGNMENT_ANSWER_SHARE_REQUIRED", "学生尚未同意分享答案")
	}
	if !row.PracticeSetID.Valid {
		return uid, id, student, uuid.Nil, errPrecond("CONTENT_UNAVAILABLE", "练习集尚未生成")
	}
	return uid, id, student, uuid.UUID(row.PracticeSetID.Bytes), nil
}
