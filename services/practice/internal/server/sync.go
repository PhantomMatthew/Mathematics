package server

// practice_data 同步域（SYNC_PROTOCOL.md v1.0 §2）：
// 上行仅 practice_attempts（append-only，永不冲突）；下行四类实体共用 practice_sync_seq 序列。

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/google/uuid"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/types/known/timestamppb"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/syncguard"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

const (
	maxPushBatch = 200 // SYNC_PROTOCOL.md §4.1
	maxPullLimit = 500 // §5.2
)

// syncPayloadJSON 下行 payload 编码契约（SYNC_PROTOCOL.md §3.3）：
// protojson 默认输出 RFC3339 时间字符串与枚举名；UseProtoNames 保持 snake_case 键。
var syncPayloadJSON = protojson.MarshalOptions{UseProtoNames: true}

// ================= SyncPush =================

func (s *PracticeServer) SyncPush(ctx context.Context, req *practicev1.SyncPushRequest) (*practicev1.SyncPushResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if len(req.Mutations) > maxPushBatch {
		return nil, status.Error(codes.ResourceExhausted, "BATCH_TOO_LARGE: max 200 mutations")
	}

	resp := &practicev1.SyncPushResponse{
		Results:    make([]*practicev1.MutationResult, 0, len(req.Mutations)),
		ServerTime: timestamppb.Now(),
	}
	for _, m := range req.Mutations {
		resp.Results = append(resp.Results, s.processAttemptMutation(ctx, uid, m))
	}
	return resp, nil
}

// processAttemptMutation 逐条处理：每条独立事务、独立裁决（§4.2），一条失败不影响其他。
// append-only：attempt 主键即 mutation_id（客户端 UUID），永不冲突（§6.1）。
func (s *PracticeServer) processAttemptMutation(ctx context.Context, uid uuid.UUID, m *practicev1.AttemptMutation) *practicev1.MutationResult {
	mutationID, err := uuid.Parse(m.MutationId)
	if err != nil {
		return attemptErrResult(m, "VALIDATION_FAILED", "invalid mutation_id")
	}

	// 幂等：命中已处理记录直接返回首次结果（§4.3）
	q := sqlcdb.New(s.pool)
	if prev, err := q.GetProcessedMutation(ctx, mutationID); err == nil {
		var stored practicev1.MutationResult
		if json.Unmarshal(prev.Result, &stored) == nil {
			stored.Status = "duplicate"
			return &stored
		}
	}

	itemID, err := uuid.Parse(m.ItemId)
	if err != nil {
		return attemptErrResult(m, "VALIDATION_FAILED", "invalid item_id")
	}
	problemID, err := uuid.Parse(m.ProblemId)
	if err != nil {
		return attemptErrResult(m, "VALIDATION_FAILED", "invalid problem_id")
	}
	attemptedAt := m.AttemptedAt.AsTime()
	if attemptedAt.IsZero() {
		attemptedAt = time.Now()
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return attemptErrResult(m, "INTERNAL", "begin tx")
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)
	item, err := tq.GetSetItem(ctx, itemID)
	if err != nil || item.ProblemID != problemID {
		return attemptErrResult(m, "VALIDATION_FAILED", "unknown item_id or mismatched problem_id")
	}
	if _, err := tq.GetPracticeSetForUpdate(ctx, sqlcdb.GetPracticeSetForUpdateParams{ID: item.SetID, UserID: uid}); err != nil {
		return attemptErrResult(m, "VALIDATION_FAILED", "practice set unavailable")
	}

	var result *practicev1.MutationResult
	attempt, err := tq.InsertAttemptFromSync(ctx, sqlcdb.InsertAttemptFromSyncParams{
		ID: mutationID, ItemID: itemID, ProblemID: problemID, UserID: uid,
		UserAnswer:  pgtype.Text{String: m.UserAnswer, Valid: m.UserAnswer != ""},
		DurationMs:  pgtype.Int4{Int32: m.DurationMs, Valid: m.DurationMs > 0},
		AttemptedAt: attemptedAt,
	})
	switch {
	case errors.Is(err, pgx.ErrNoRows):
		// 主键冲突但幂等表未命中（清理窗口后的边界）：不产生第二条，按 duplicate 应答
		result = &practicev1.MutationResult{MutationId: m.MutationId, Status: "duplicate"}
	case isFKViolation(err):
		// item_id 引用了服务端不存在的练习项（套卷未同步到客户端即作答）
		result = attemptErrResult(m, "VALIDATION_FAILED", "unknown item_id")
	case err != nil:
		result = attemptErrResult(m, "APPLY_FAILED", err.Error())
	default:
		result = &practicev1.MutationResult{MutationId: m.MutationId, Status: "applied", SyncSeq: attempt.SyncSeq}
	}

	// 结果落幂等表（与业务写入同事务，重试得到一致响应）
	if raw, err := json.Marshal(result); err == nil {
		_ = tq.InsertProcessedMutation(ctx, sqlcdb.InsertProcessedMutationParams{
			MutationID: mutationID, UserID: uid, Result: raw,
		})
	}

	if result.Status == "applied" || result.Status == "duplicate" {
		if err := tx.Commit(ctx); err != nil {
			return attemptErrResult(m, "INTERNAL", "commit tx")
		}
	}
	return result
}

func isFKViolation(err error) bool {
	var pgErr *pgconn.PgError
	return errors.As(err, &pgErr) && pgErr.Code == "23503"
}

func attemptErrResult(m *practicev1.AttemptMutation, code, msg string) *practicev1.MutationResult {
	return &practicev1.MutationResult{MutationId: m.MutationId, Status: "error", Code: code, Message: msg}
}

// ================= SyncPull =================

func (s *PracticeServer) SyncPull(ctx context.Context, req *practicev1.SyncPullRequest) (*practicev1.SyncPullResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	limit := req.Limit
	if limit <= 0 || limit > maxPullLimit {
		limit = maxPullLimit
	}
	tx, floor, err := syncguard.BeginPull(ctx, s.pool, "practice_sync_seq", "practice_data")
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin pull: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	if req.Cursor > 0 && req.Cursor < floor {
		return nil, status.Errorf(codes.FailedPrecondition, "CURSOR_EXPIRED min_available_seq=%d", floor)
	}

	fetch := limit + 1 // limit+1 判 has_more
	problems, err := q.PullProblemChanges(ctx, sqlcdb.PullProblemChangesParams{
		UserID: uid, SyncSeq: req.Cursor, Limit: fetch,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "pull problems: %v", err)
	}
	sets, err := q.PullSetChanges(ctx, sqlcdb.PullSetChangesParams{
		UserID: uid, SyncSeq: req.Cursor, Limit: fetch,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "pull sets: %v", err)
	}
	items, err := q.PullItemChanges(ctx, sqlcdb.PullItemChangesParams{
		UserID: uid, SyncSeq: req.Cursor, Limit: fetch,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "pull items: %v", err)
	}
	attempts, err := q.PullAttemptChanges(ctx, sqlcdb.PullAttemptChangesParams{
		UserID: uid, SyncSeq: req.Cursor, Limit: fetch,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "pull attempts: %v", err)
	}

	changes := make([]*practicev1.Change, 0,
		len(problems)+len(sets)+len(items)+len(attempts))
	for _, p := range problems {
		content := p.Content
		entity := bankSyncEntity("generated_problem", p.VerifyMethod.String == "BANK")
		if entity == "bank_problem" {
			content = stripBankAnswers(p.Content)
		}
		payload, _ := json.Marshal(problemSyncPayload{
			ID: p.ID, TaskID: p.TaskID, MistakeID: p.MistakeID, Content: content,
			ConfidenceScore: p.ConfidenceScore, VerifyMethod: p.VerifyMethod,
			Status: p.Status, Simhash: p.Simhash, CreatedAt: p.CreatedAt, SyncSeq: p.SyncSeq,
		})
		changes = append(changes, &practicev1.Change{
			SyncSeq: p.SyncSeq, EntityType: entity, EntityId: p.ID.String(),
			Op: "upsert", Payload: payload,
		})
	}
	for _, set := range sets {
		// 下行 payload 编码契约（§3.3）：protojson 输出 RFC3339 时间字符串与枚举名，snake_case 键
		payload, err := syncPayloadJSON.Marshal(setToProto(set))
		if err != nil {
			return nil, status.Errorf(codes.Internal, "marshal set: %v", err)
		}
		entity := bankSyncEntity("practice_set", set.Source == "BANK")
		changes = append(changes, &practicev1.Change{
			SyncSeq: set.SyncSeq, EntityType: entity, EntityId: set.ID.String(),
			Op: "upsert", Payload: payload,
		})
	}
	for _, it := range items {
		payload, _ := json.Marshal(it)
		entity := bankSyncEntity("practice_item", it.IsBank)
		changes = append(changes, &practicev1.Change{
			SyncSeq: it.SyncSeq, EntityType: entity, EntityId: it.ID.String(),
			Op: "upsert", Payload: payload,
		})
	}
	for _, a := range attempts {
		// 简评仅成绩单可见：同步可能在套卷完结前送达，不能直接序列化 SQL 模型。
		payload, _ := json.Marshal(attemptSyncPayload{
			ID: a.ID, ItemID: a.ItemID, ProblemID: a.ProblemID, UserID: a.UserID,
			UserAnswer: a.UserAnswer, IsCorrect: a.IsCorrect, ScoreRatio: a.ScoreRatio, GradedBy: a.GradedBy,
			DurationMs: a.DurationMs, Reported: a.Reported, AttemptedAt: a.AttemptedAt,
			SyncSeq: a.SyncSeq, GradeRetryCount: a.GradeRetryCount,
			GradeLastError: a.GradeLastError, MasteryBackfillAt: a.MasteryBackfillAt,
			Provisional: a.Provisional,
		})
		entity := bankSyncEntity("practice_attempt", a.IsBank)
		changes = append(changes, &practicev1.Change{
			SyncSeq: a.SyncSeq, EntityType: entity, EntityId: a.ID.String(),
			Op: "upsert", Payload: payload,
		})
	}

	// 归并排序（四个序列各自有序，数据量小用插入排序保持简单）
	for i := 1; i < len(changes); i++ {
		for j := i; j > 0 && changes[j].SyncSeq < changes[j-1].SyncSeq; j-- {
			changes[j], changes[j-1] = changes[j-1], changes[j]
		}
	}

	resp := &practicev1.SyncPullResponse{ServerTime: timestamppb.Now()}
	if len(changes) > int(limit) {
		changes = changes[:limit]
		resp.HasMore = true
	}
	resp.Changes = changes
	if n := len(changes); n > 0 {
		resp.NextCursor = changes[n-1].SyncSeq
	} else {
		resp.NextCursor = req.Cursor
	}
	return resp, nil
}

// attemptSyncPayload 保留既有作答同步字段，不包含仅 GetResult 可见的 grading_comment。
type attemptSyncPayload struct {
	ID                uuid.UUID          `json:"id"`
	ItemID            uuid.UUID          `json:"item_id"`
	ProblemID         uuid.UUID          `json:"problem_id"`
	UserID            uuid.UUID          `json:"user_id"`
	UserAnswer        pgtype.Text        `json:"user_answer"`
	IsCorrect         pgtype.Bool        `json:"is_correct"`
	ScoreRatio        pgtype.Float8      `json:"score_ratio"` // 部分分得分率；得分点明细(rubric)与简评同属成绩单，不下行
	GradedBy          pgtype.Text        `json:"graded_by"`
	DurationMs        pgtype.Int4        `json:"duration_ms"`
	Reported          bool               `json:"reported"`
	AttemptedAt       time.Time          `json:"attempted_at"`
	SyncSeq           int64              `json:"sync_seq"`
	GradeRetryCount   int16              `json:"grade_retry_count"`
	GradeLastError    pgtype.Text        `json:"grade_last_error"`
	MasteryBackfillAt pgtype.Timestamptz `json:"mastery_backfill_at"`
	Provisional       bool               `json:"provisional"`
}

// problemSyncPayload generated_problems 下行载体（剥离 embedding，同步通道不搬向量）。
func bankSyncEntity(kind string, bank bool) string {
	if !bank {
		return kind
	}
	switch kind {
	case "generated_problem":
		return "bank_problem"
	case "practice_set":
		return "bank_practice_set"
	case "practice_item":
		return "bank_practice_item"
	case "practice_attempt":
		return "bank_practice_attempt"
	default:
		return kind
	}
}

func stripBankAnswers(raw []byte) []byte {
	var body map[string]any
	if json.Unmarshal(raw, &body) != nil {
		return raw
	}
	delete(body, "answer")
	delete(body, "analysis")
	delete(body, "rubric")
	out, err := json.Marshal(body)
	if err != nil {
		return raw
	}
	return out
}

type problemSyncPayload struct {
	ID              uuid.UUID     `json:"id"`
	TaskID          pgtype.UUID   `json:"task_id"`
	MistakeID       pgtype.UUID   `json:"mistake_id"`
	Content         []byte        `json:"content"`
	ConfidenceScore pgtype.Float4 `json:"confidence_score"`
	VerifyMethod    pgtype.Text   `json:"verify_method"`
	Status          string        `json:"status"`
	Simhash         pgtype.Int8   `json:"simhash"`
	CreatedAt       time.Time     `json:"created_at"`
	SyncSeq         int64         `json:"sync_seq"`
}
