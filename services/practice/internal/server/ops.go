// 运维面（internal-only，见 cmd 的 RequireInternalMethods）：举报题审核与判分死信处置，
// 取代 ARCHITECTURE.md §9.4 原手工 SQL runbook。所有写操作条件更新，重复调用幂等。
package server

import (
	"context"
	"errors"
	"log"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

const (
	opsDefaultLimit = 50
	opsMaxLimit     = 200
)

// OpsMethods 必须限定为 internal 服务令牌的方法全集（cmd 传给 auth.RequireInternalMethods）。
var OpsMethods = []string{
	"/practice.v1.PracticeOpsService/ListFlaggedProblems",
	"/practice.v1.PracticeOpsService/ResolveFlaggedProblem",
	"/practice.v1.PracticeOpsService/ListGradingDeadLetters",
	"/practice.v1.PracticeOpsService/RequeueGrading",
}

type OpsServer struct {
	practicev1.UnimplementedPracticeOpsServiceServer
	pool *pgxpool.Pool
}

func NewOpsServer(pool *pgxpool.Pool) *OpsServer { return &OpsServer{pool: pool} }

func opsPage(limit, offset int32) (int32, int32) {
	if limit <= 0 {
		limit = opsDefaultLimit
	}
	if limit > opsMaxLimit {
		limit = opsMaxLimit
	}
	if offset < 0 {
		offset = 0
	}
	return limit, offset
}

func (s *OpsServer) ListFlaggedProblems(ctx context.Context, req *practicev1.ListFlaggedProblemsRequest) (*practicev1.ListFlaggedProblemsResponse, error) {
	limit, offset := opsPage(req.Limit, req.Offset)
	rows, err := sqlcdb.New(s.pool).ListFlaggedProblems(ctx, sqlcdb.ListFlaggedProblemsParams{Limit: limit, Offset: offset})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list flagged problems: %v", err)
	}
	resp := &practicev1.ListFlaggedProblemsResponse{}
	for _, r := range rows {
		resp.Problems = append(resp.Problems, &practicev1.FlaggedProblem{
			ProblemId: r.ID.String(), UserId: r.UserID.String(),
			ContentJson: string(r.Content), CreatedAt: timestamppb.New(r.CreatedAt),
		})
	}
	return resp, nil
}

func (s *OpsServer) ResolveFlaggedProblem(ctx context.Context, req *practicev1.ResolveFlaggedProblemRequest) (*practicev1.ResolveFlaggedProblemResponse, error) {
	pid, err := uuid.Parse(req.ProblemId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid problem_id")
	}
	var target string
	switch req.Resolution {
	case practicev1.FlagResolution_DISABLE:
		target = "REMOVED"
	case practicev1.FlagResolution_DISMISS:
		target = "ACTIVE"
	default:
		return nil, status.Error(codes.InvalidArgument, "resolution required")
	}
	q := sqlcdb.New(s.pool)
	n, err := q.ResolveFlaggedProblem(ctx, sqlcdb.ResolveFlaggedProblemParams{ID: pid, Status: target})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "resolve flagged problem: %v", err)
	}
	if n == 0 {
		// 已是目标状态视为幂等成功；其他状态（含从未被举报）拒绝，防误改
		cur, err := q.GetProblemStatus(ctx, pid)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Error(codes.NotFound, "problem not found")
		}
		if err != nil {
			return nil, status.Errorf(codes.Internal, "get problem status: %v", err)
		}
		if cur != target {
			return nil, status.Errorf(codes.FailedPrecondition, "problem status is %s, not FLAGGED", cur)
		}
		return &practicev1.ResolveFlaggedProblemResponse{}, nil
	}
	log.Printf("举报题已处置: problem=%s -> %s", pid, target)
	return &practicev1.ResolveFlaggedProblemResponse{}, nil
}

func (s *OpsServer) ListGradingDeadLetters(ctx context.Context, req *practicev1.ListGradingDeadLettersRequest) (*practicev1.ListGradingDeadLettersResponse, error) {
	limit, offset := opsPage(req.Limit, req.Offset)
	rows, err := sqlcdb.New(s.pool).ListGradingDeadLetters(ctx, sqlcdb.ListGradingDeadLettersParams{Limit: limit, Offset: offset})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list dead letters: %v", err)
	}
	resp := &practicev1.ListGradingDeadLettersResponse{}
	for _, r := range rows {
		resp.DeadLetters = append(resp.DeadLetters, &practicev1.GradingDeadLetter{
			AttemptId: r.ID.String(), ItemId: r.ItemID.String(), UserId: r.UserID.String(),
			SetId: r.SetID.String(), SourceMistakeId: r.SourceMistakeID.String(),
			UserAnswer: r.UserAnswer.String, GradeRetryCount: int32(r.GradeRetryCount),
			GradeLastError: r.GradeLastError.String, ContentJson: string(r.Content),
		})
	}
	return resp, nil
}

func (s *OpsServer) RequeueGrading(ctx context.Context, req *practicev1.RequeueGradingRequest) (*practicev1.RequeueGradingResponse, error) {
	aid, err := uuid.Parse(req.AttemptId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid attempt_id")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin requeue: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	attempt, err := q.GetAttemptForReview(ctx, aid)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "attempt not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "get attempt: %v", err)
	}
	if _, err := q.GetPracticeSetForUpdate(ctx, sqlcdb.GetPracticeSetForUpdateParams{ID: attempt.SetID, UserID: attempt.UserID}); err != nil {
		return nil, status.Errorf(codes.Internal, "lock requeued set: %v", err)
	}
	n, err := q.RequeueDeadLetterAttempt(ctx, aid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "requeue grading: %v", err)
	}
	if n == 0 {
		st, err := q.GetAttemptGradeState(ctx, aid)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Error(codes.NotFound, "attempt not found")
		}
		if err != nil {
			return nil, status.Errorf(codes.Internal, "get attempt: %v", err)
		}
		// 已在判分队列（重复调用）幂等成功；已判分或其他状态拒绝，避免覆盖既有判分
		if st.IsCorrect.Valid || st.GradedBy.Valid {
			return nil, status.Error(codes.FailedPrecondition, "attempt is not a pending dead letter")
		}
		return &practicev1.RequeueGradingResponse{}, nil
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit requeue: %v", err)
	}
	log.Printf("判分死信已重排队: attempt=%s", aid)
	return &practicev1.RequeueGradingResponse{}, nil
}
