// Package server 实现 ReviewService gRPC 接口（ARCHITECTURE.md §8）。
// 复习算法唯一实现：pkg/reviewengine（跨端一致性基准 review_algorithm_test_cases.json）。
// plan 参数为服务端权威（SYNC_PROTOCOL.md §6.1：客户端只 push logs，不 push plans）。
package server

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/google/uuid"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/pkg/reviewengine"
	"github.com/phantommatthew/mathematics/pkg/syncguard"
	"github.com/phantommatthew/mathematics/services/review/internal/repo/sqlcdb"
)

const (
	maxPullLimit          = 500
	maxPushBatch          = 200 // SYNC_PROTOCOL.md §4.1（对齐 mistake/practice）
	defaultNewQuotaPerDay = 20  // 新错题每日配额默认值（可用 WithNewQuota 覆盖；Nacos 配置中心接入后走配置下发）
)

type ReviewServer struct {
	reviewv1.UnimplementedReviewServiceServer
	pool     *pgxpool.Pool
	newQuota int32
	reminder ReminderPusher // 复习提醒入队（默认 Noop，cmd 按 REDIS_ADDR 注入）
}

// WithNewQuota 覆盖新错题每日配额（cmd 从环境变量注入）。
func WithNewQuota(n int32) func(*ReviewServer) {
	return func(s *ReviewServer) {
		if n > 0 {
			s.newQuota = n
		}
	}
}

// WithReminderPusher 注入复习提醒入队器（nil 时保持 Noop）。
func WithReminderPusher(p ReminderPusher) func(*ReviewServer) {
	return func(s *ReviewServer) {
		if p != nil {
			s.reminder = p
		}
	}
}

func NewReviewServer(pool *pgxpool.Pool, opts ...func(*ReviewServer)) *ReviewServer {
	s := &ReviewServer{pool: pool, newQuota: defaultNewQuotaPerDay, reminder: NoopReminderPusher{}}
	for _, o := range opts {
		o(s)
	}
	return s
}

// userID 取已鉴权用户（拦截器注入；开发模式回退 x-user-id，见 pkg/auth）。
func userID(ctx context.Context) (uuid.UUID, error) {
	return auth.UserIDFromContext(ctx)
}

// ================= 计划管理 =================

func (s *ReviewServer) CreatePlan(ctx context.Context, req *reviewv1.CreatePlanRequest) (*reviewv1.ReviewPlan, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	mistakeID, err := uuid.Parse(req.MistakeId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid mistake_id")
	}
	plan, err := createPlanForMistake(ctx, sqlcdb.New(s.pool), uid, mistakeID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "create plan: %v", err)
	}
	// 复习提醒入队（同 plan_id 重 Push 即改期，幂等回读路径重推无害）
	pushReminder(ctx, s.reminder, plan.ID, uid, plan.NextReviewAt)
	mastery, err := masteryOf(ctx, sqlcdb.New(s.pool), uid, mistakeID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load mastery: %v", err)
	}
	return planToProto(plan, mastery), nil
}

// createPlanForMistake 建计划共用逻辑（CreatePlan RPC 与 mistake.confirmed 事件消费共用）。
// 首次复习：次日（review_algorithm_test_cases.json rules[8]）；
// 幂等：同一错题重复触发不产生第二个计划（ON CONFLICT DO NOTHING 后回读）。
func createPlanForMistake(ctx context.Context, q *sqlcdb.Queries, uid, mistakeID uuid.UUID) (sqlcdb.ReviewPlan, error) {
	row, err := q.CreatePlan(ctx, sqlcdb.CreatePlanParams{
		UserID: uid, MistakeID: mistakeID,
		NextReviewAt: time.Now().Add(24 * time.Hour),
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return q.GetPlanByMistake(ctx, sqlcdb.GetPlanByMistakeParams{UserID: uid, MistakeID: mistakeID})
	}
	if err != nil {
		return sqlcdb.ReviewPlan{}, err
	}
	return row, nil
}

func (s *ReviewServer) GetPlanByMistake(ctx context.Context, req *reviewv1.GetPlanByMistakeRequest) (*reviewv1.ReviewPlan, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	mistakeID, err := uuid.Parse(req.MistakeId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid mistake_id")
	}
	row, err := sqlcdb.New(s.pool).GetPlanByMistake(ctx,
		sqlcdb.GetPlanByMistakeParams{UserID: uid, MistakeID: mistakeID})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "plan not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "get plan: %v", err)
	}
	mastery, err := masteryOf(ctx, sqlcdb.New(s.pool), uid, mistakeID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load mastery: %v", err)
	}
	return planToProto(row, mastery), nil
}

func (s *ReviewServer) GetTodayQueue(ctx context.Context, req *reviewv1.GetTodayQueueRequest) (*reviewv1.GetTodayQueueResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	limit := req.Limit
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	rows, err := sqlcdb.New(s.pool).GetTodayQueue(ctx,
		sqlcdb.GetTodayQueueParams{UserID: uid, Limit: limit})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "today queue: %v", err)
	}
	// 今日剩余新增配额 = 日配额 - 今天已建计划数（客户端据此提示「今日新学 N/M」）
	used, err := sqlcdb.New(s.pool).CountPlansCreatedToday(ctx, uid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "count today plans: %v", err)
	}
	remaining := int64(s.newQuota) - used
	if remaining < 0 {
		remaining = 0
	}
	// mastery 冗余自 mistakes（proto field 9）：批量取回避免 N+1，practice 智能组卷按此过滤
	mistakeIDs := make([]uuid.UUID, 0, len(rows))
	for _, row := range rows {
		mistakeIDs = append(mistakeIDs, row.MistakeID)
	}
	masteries, err := masteryMapOf(ctx, sqlcdb.New(s.pool), uid, mistakeIDs)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load masteries: %v", err)
	}
	resp := &reviewv1.GetTodayQueueResponse{NewQuota: int32(remaining)}
	for _, row := range rows {
		resp.Items = append(resp.Items, &reviewv1.TodayQueueItem{
			Plan:      planToProto(row, masteries[row.MistakeID]),
			MistakeId: row.MistakeID.String(),
		})
	}
	return resp, nil
}

// ================= 复习提交（服务端权威调度） =================

func (s *ReviewServer) SubmitReviewLog(ctx context.Context, req *reviewv1.SubmitReviewLogRequest) (*reviewv1.ReviewPlan, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	grade, ok := gradeFromProto(req.Grade)
	if !ok {
		return nil, status.Error(codes.InvalidArgument, "invalid grade")
	}
	logID, err := uuid.Parse(req.Id)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid log id")
	}
	planID, err := uuid.Parse(req.PlanId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid plan_id")
	}
	mistakeID, err := uuid.Parse(req.MistakeId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid mistake_id")
	}
	reviewedAt := req.ReviewedAt.AsTime()
	if reviewedAt.IsZero() {
		reviewedAt = time.Now()
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)

	plan, err := applyGrade(ctx, sqlcdb.New(tx), uid, planID, mistakeID, logID, grade, req.DurationMs, reviewedAt)
	if err != nil {
		return nil, err
	}
	// review.completed → stats-svc（§5.2），与业务写库同事务（outbox，§5.3）
	ev, err := eventbus.NewEvent(eventbus.TopicReviewCompleted, reviewCompletedPayload{
		UserID: uid.String(), MistakeID: mistakeID.String(),
		PlanID: planID.String(), Grade: string(grade),
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "build event: %v", err)
	}
	if err := outbox.NewPublisher().PublishTx(ctx, tx, eventbus.TopicReviewCompleted, uid.String(), ev); err != nil {
		return nil, status.Errorf(codes.Internal, "publish event: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	// 提交成功后按新的 next_review_at 重排提醒（同 plan_id 覆盖旧调度）
	pushReminder(ctx, s.reminder, planID, uid, plan.NextReviewAt)
	mastery, err := masteryOf(ctx, sqlcdb.New(s.pool), uid, mistakeID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load mastery: %v", err)
	}
	return planToProto(*plan, mastery), nil
}

// reviewCompletedPayload review.completed 事件载荷（stats-svc 消费）。
type reviewCompletedPayload struct {
	UserID    string `json:"user_id"`
	MistakeID string `json:"mistake_id"`
	PlanID    string `json:"plan_id"`
	Grade     string `json:"grade"`
}

// applyGrade 核心流程：幂等插日志 → 锁计划 → 跑算法 → 更新（事务内）。
// 重复 log id 时返回当前计划（幂等语义：结果与首次一致）。
func applyGrade(ctx context.Context, q *sqlcdb.Queries, uid, planID, mistakeID, logID uuid.UUID,
	grade reviewengine.Grade, durationMs int32, reviewedAt time.Time) (*sqlcdb.ReviewPlan, error) {

	_, err := q.InsertReviewLog(ctx, sqlcdb.InsertReviewLogParams{
		ID: logID, PlanID: planID, UserID: uid, MistakeID: mistakeID,
		Grade:      gradeToDB(grade),
		DurationMs: pgtype.Int4{Int32: durationMs, Valid: durationMs > 0},
		ReviewedAt: reviewedAt,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		// 幂等命中：日志已存在，不重跑算法，返回当前计划
		plan, err := q.GetPlanForUpdate(ctx, sqlcdb.GetPlanForUpdateParams{ID: planID, UserID: uid})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "reload plan: %v", err)
		}
		return &plan, nil
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "insert log: %v", err)
	}

	plan, err := q.GetPlanForUpdate(ctx, sqlcdb.GetPlanForUpdateParams{ID: planID, UserID: uid})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "plan not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "lock plan: %v", err)
	}

	// 掌握度权威值在 mistakes.mastery（plan 无 mastery 列），同事务锁定读取供算法迁移判断
	oldMastery, err := q.GetMistakeMasteryForUpdate(ctx, sqlcdb.GetMistakeMasteryForUpdateParams{ID: mistakeID, UserID: uid})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "lock mistake mastery: %v", err)
	}

	next := reviewengine.Schedule(stateFromDB(plan, reviewengine.Mastery(oldMastery)), grade)
	updated, err := q.UpdatePlanAfterReview(ctx, sqlcdb.UpdatePlanAfterReviewParams{
		ID: planID, UserID: uid,
		IntervalDays:          next.IntervalDays,
		EaseFactor:            next.EaseFactor,
		ReviewCount:           int32(next.ReviewCount),
		LapseCount:            int32(next.LapseCount),
		ConsecutiveRemembered: int32(next.ConsecutiveRemembered),
		NextReviewAt:          reviewengine.NextReviewAt(next, reviewedAt),
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "update plan: %v", err)
	}
	if err := syncMistakeMastery(ctx, q, uid, mistakeID, oldMastery, next.Mastery); err != nil {
		return nil, err
	}
	return &updated, nil
}

// syncMistakeMastery 掌握度实际变化时回写 mistakes.mastery（mastery_changed_at 由 SQL 内 CASE WHEN 维护）。
// 未变化时不写，避免触发 mistakes 的 updated_at 触碰触发器制造同步噪音。
func syncMistakeMastery(ctx context.Context, q *sqlcdb.Queries, uid, mistakeID uuid.UUID,
	oldMastery sqlcdb.MasteryStatus, newMastery reviewengine.Mastery) error {
	if sqlcdb.MasteryStatus(newMastery) == oldMastery {
		return nil
	}
	if err := q.UpdateMistakeMastery(ctx, sqlcdb.UpdateMistakeMasteryParams{
		ID: mistakeID, UserID: uid, Mastery: sqlcdb.MasteryStatus(newMastery),
	}); err != nil {
		return status.Errorf(codes.Internal, "update mistake mastery: %v", err)
	}
	return nil
}

// ================= 判分回灌（practice.graded 补偿通道） =================

func (s *ReviewServer) ApplyPracticeResult(ctx context.Context, req *reviewv1.ApplyPracticeResultRequest) (*reviewv1.ReviewPlan, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	mistakeID, err := uuid.Parse(req.MistakeId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid mistake_id")
	}
	attemptID, err := uuid.Parse(req.AttemptId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid attempt_id")
	}
	plan, err := applyPracticeResult(ctx, s.pool, uid, mistakeID, attemptID, passedForReview(req.IsCorrect, req.ScoreRatio))
	if err != nil {
		return nil, err
	}
	// 判分回灌会改 next_review_at（RPC 补偿通道），提醒重排
	pushReminder(ctx, s.reminder, plan.ID, uid, plan.NextReviewAt)
	mastery, err := masteryOf(ctx, sqlcdb.New(s.pool), uid, mistakeID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load mastery: %v", err)
	}
	return planToProto(*plan, mastery), nil
}

// applyPracticeResult 判分回灌共用逻辑（ApplyPracticeResult RPC 与 practice.graded 事件消费共用）。
// 幂等：attempt_id 作 processed_events 去重键（MQ at-least-once，§5.3）。
// 去重键在事务内先行插入：RPC 补偿通道与 Kafka 事件通道并发携带同一 attempt_id 时，
// 后到的 ON CONFLICT 阻塞至先到事务提交，返回 ErrNoRows 即回滚跳过，只生效一次。
func applyPracticeResult(ctx context.Context, pool *pgxpool.Pool, uid, mistakeID, attemptID uuid.UUID, isCorrect bool) (*sqlcdb.ReviewPlan, error) {
	// §8.4 映射：答对 → REMEMBERED；答错 → FORGOT
	grade := reviewengine.GradeForgot
	if isCorrect {
		grade = reviewengine.GradeRemembered
	}

	tx, err := pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)

	if _, err := tq.InsertProcessedEvent(ctx, attemptID); errors.Is(err, pgx.ErrNoRows) {
		// 幂等命中：不重跑算法，回读当前计划返回（本事务无写，随 defer 回滚）
		plan, err := tq.GetPlanByMistake(ctx, sqlcdb.GetPlanByMistakeParams{UserID: uid, MistakeID: mistakeID})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "reload plan: %v", err)
		}
		return &plan, nil
	} else if err != nil {
		return nil, status.Errorf(codes.Internal, "mark event: %v", err)
	}

	// 判分回灌直接更新计划（不回灌时写日志，日志属于学生主动复习行为）。
	// 锁顺序与 SubmitReviewLog 一致：先 plan 后 mistake，避免相反锁序构成死锁环。
	plan, err := tq.GetPlanByMistakeForUpdate(ctx, sqlcdb.GetPlanByMistakeForUpdateParams{UserID: uid, MistakeID: mistakeID})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "plan not found for mistake")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "lock plan: %v", err)
	}
	oldMastery, err := tq.GetMistakeMasteryForUpdate(ctx, sqlcdb.GetMistakeMasteryForUpdateParams{ID: mistakeID, UserID: uid})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "lock mistake mastery: %v", err)
	}
	next := reviewengine.Schedule(stateFromDB(plan, reviewengine.Mastery(oldMastery)), grade)
	updated, err := tq.UpdatePlanAfterReview(ctx, sqlcdb.UpdatePlanAfterReviewParams{
		ID: plan.ID, UserID: uid,
		IntervalDays:          next.IntervalDays,
		EaseFactor:            next.EaseFactor,
		ReviewCount:           int32(next.ReviewCount),
		LapseCount:            int32(next.LapseCount),
		ConsecutiveRemembered: int32(next.ConsecutiveRemembered),
		NextReviewAt:          reviewengine.NextReviewAt(next, time.Now()),
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "update plan: %v", err)
	}
	if err := syncMistakeMastery(ctx, tq, uid, mistakeID, oldMastery, next.Mastery); err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return &updated, nil
}

// ================= 同步（scope=review_data） =================

func (s *ReviewServer) SyncPush(ctx context.Context, req *reviewv1.SyncPushRequest) (*reviewv1.SyncPushResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if len(req.Mutations) > maxPushBatch {
		return nil, status.Error(codes.ResourceExhausted, "BATCH_TOO_LARGE: max 200 mutations")
	}
	resp := &reviewv1.SyncPushResponse{
		Results:    make([]*reviewv1.MutationResult, 0, len(req.Mutations)),
		ServerTime: timestamppb.Now(),
	}
	for _, m := range req.Mutations {
		resp.Results = append(resp.Results, s.processSyncMutation(ctx, uid, m))
	}
	return resp, nil
}

// processSyncMutation 逐条处理：每条独立事务、独立裁决（§4.2），一条失败不影响其他。
// 幂等语义对齐 mistake-svc：只有终态（applied/conflict/duplicate）结果落幂等表（与业务写同事务提交）；
// error 结果（VALIDATION_FAILED/APPLY_FAILED/INTERNAL）随回滚丢弃，客户端重试可重新执行。
func (s *ReviewServer) processSyncMutation(ctx context.Context, uid uuid.UUID, m *reviewv1.ReviewLogMutation) *reviewv1.MutationResult {
	result := &reviewv1.MutationResult{MutationId: m.MutationId}
	fail := func(code, msg string) *reviewv1.MutationResult {
		result.Status, result.Code, result.Message = "error", code, msg
		return result
	}

	mutationID, err := uuid.Parse(m.MutationId)
	if err != nil {
		return fail("VALIDATION_FAILED", "invalid mutation_id")
	}

	// 幂等（§4.3）：命中已处理记录直接返回首次结果
	if prev, err := sqlcdb.New(s.pool).GetProcessedMutation(ctx, mutationID); err == nil {
		var stored reviewv1.MutationResult
		if json.Unmarshal(prev.Result, &stored) == nil {
			stored.Status = "duplicate"
			return &stored
		}
	}

	log := m.Log
	if log == nil {
		return fail("VALIDATION_FAILED", "log required")
	}
	grade, ok := gradeFromProto(log.Grade)
	if !ok {
		return fail("VALIDATION_FAILED", "invalid grade")
	}
	logID, err := uuid.Parse(log.Id)
	if err != nil {
		return fail("VALIDATION_FAILED", "invalid log id")
	}
	planID, err := uuid.Parse(log.PlanId)
	if err != nil {
		return fail("VALIDATION_FAILED", "invalid plan_id")
	}
	mistakeID, err := uuid.Parse(log.MistakeId)
	if err != nil {
		return fail("VALIDATION_FAILED", "invalid mistake_id")
	}
	reviewedAt := log.ReviewedAt.AsTime()
	if reviewedAt.IsZero() {
		reviewedAt = time.Now()
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return fail("INTERNAL", "begin tx")
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)

	plan, err := applyGrade(ctx, tq, uid, planID, mistakeID, logID, grade, log.DurationMs, reviewedAt)
	if err != nil {
		return fail("APPLY_FAILED", err.Error())
	}
	result.Status, result.SyncSeq = "applied", plan.SyncSeq

	// 终态结果落幂等表（与业务写同事务）；commit 失败整体回滚（含幂等记录），客户端重试可恢复
	if raw, err := json.Marshal(result); err == nil {
		_ = tq.InsertProcessedMutation(ctx, sqlcdb.InsertProcessedMutationParams{
			MutationID: mutationID, UserID: uid, Result: raw,
		})
	}
	if err := tx.Commit(ctx); err != nil {
		return fail("INTERNAL", "commit tx")
	}
	// 离线同步上行的复习记录同样重排提醒（next_review_at 已变）
	pushReminder(ctx, s.reminder, planID, uid, plan.NextReviewAt)
	return result
}

func (s *ReviewServer) SyncPull(ctx context.Context, req *reviewv1.SyncPullRequest) (*reviewv1.SyncPullResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	limit := req.Limit
	if limit <= 0 || limit > maxPullLimit {
		limit = maxPullLimit
	}
	tx, floor, err := syncguard.BeginPull(ctx, s.pool, "review_sync_seq", "review_data")
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin pull: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	if req.Cursor > 0 && req.Cursor < floor {
		return nil, status.Errorf(codes.FailedPrecondition, "CURSOR_EXPIRED min_available_seq=%d", floor)
	}

	plans, err := q.PullPlanChanges(ctx, sqlcdb.PullPlanChangesParams{UserID: uid, SyncSeq: req.Cursor, Limit: limit + 1})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "pull plans: %v", err)
	}
	logs, err := q.PullLogChanges(ctx, sqlcdb.PullLogChangesParams{UserID: uid, SyncSeq: req.Cursor, Limit: limit + 1})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "pull logs: %v", err)
	}

	// plan payload 的 mastery 冗余自 mistakes（proto field 9），批量取回避免 N+1
	mistakeIDs := make([]uuid.UUID, 0, len(plans))
	for _, p := range plans {
		mistakeIDs = append(mistakeIDs, p.MistakeID)
	}
	masteries, err := masteryMapOf(ctx, q, uid, mistakeIDs)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load masteries: %v", err)
	}

	changes := make([]*reviewv1.Change, 0, len(plans)+len(logs))
	for _, p := range plans {
		payload, err := syncPayloadJSON.Marshal(planToProto(p, masteries[p.MistakeID]))
		if err != nil {
			return nil, status.Errorf(codes.Internal, "marshal plan: %v", err)
		}
		changes = append(changes, &reviewv1.Change{
			SyncSeq: p.SyncSeq, EntityType: "review_plan", EntityId: p.ID.String(),
			Op: "upsert", Payload: payload,
		})
	}
	for _, l := range logs {
		// sqlc 行直出：reviewed_at 为 time.Time（RFC3339 字符串）、grade 为字符串枚举名
		payload, _ := json.Marshal(l)
		changes = append(changes, &reviewv1.Change{
			SyncSeq: l.SyncSeq, EntityType: "review_log", EntityId: l.ID.String(),
			Op: "upsert", Payload: payload,
		})
	}

	// 归并排序（两序列各自有序）
	for i := 1; i < len(changes); i++ {
		for j := i; j > 0 && changes[j].SyncSeq < changes[j-1].SyncSeq; j-- {
			changes[j], changes[j-1] = changes[j-1], changes[j]
		}
	}

	resp := &reviewv1.SyncPullResponse{ServerTime: timestamppb.Now()}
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

// ================= 辅助 =================

func stateFromDB(p sqlcdb.ReviewPlan, mastery reviewengine.Mastery) reviewengine.State {
	return reviewengine.State{
		IntervalDays:          p.IntervalDays,
		EaseFactor:            p.EaseFactor,
		ReviewCount:           int(p.ReviewCount),
		LapseCount:            int(p.LapseCount),
		ConsecutiveRemembered: int(p.ConsecutiveRemembered),
		Mastery:               mastery, // 权威值取自 mistakes.mastery（plan 无 mastery 列）
	}
}

func gradeFromProto(g commonv1.ReviewGrade) (reviewengine.Grade, bool) {
	switch g {
	case commonv1.ReviewGrade_FORGOT:
		return reviewengine.GradeForgot, true
	case commonv1.ReviewGrade_FUZZY:
		return reviewengine.GradeFuzzy, true
	case commonv1.ReviewGrade_REMEMBERED:
		return reviewengine.GradeRemembered, true
	}
	return "", false
}

func gradeToDB(g reviewengine.Grade) sqlcdb.ReviewGrade {
	return sqlcdb.ReviewGrade(g)
}

// syncPayloadJSON 下行 payload 编码契约（SYNC_PROTOCOL.md §3.3）：
// protojson 默认输出 RFC3339 时间字符串与枚举名；UseProtoNames 保持 snake_case 键。
var syncPayloadJSON = protojson.MarshalOptions{UseProtoNames: true}

// masteryFromDB DB mastery 字符串 → proto 枚举（未知值归 UNSPECIFIED）。
func masteryFromDB(m sqlcdb.MasteryStatus) commonv1.MasteryStatus {
	switch m {
	case sqlcdb.MasteryStatusUNMASTERED:
		return commonv1.MasteryStatus_UNMASTERED
	case sqlcdb.MasteryStatusREVIEWING:
		return commonv1.MasteryStatus_REVIEWING
	case sqlcdb.MasteryStatusMASTERED:
		return commonv1.MasteryStatus_MASTERED
	}
	return commonv1.MasteryStatus_MASTERY_STATUS_UNSPECIFIED
}

// masteryOf 单点读取掌握度；错题行不存在（软删后计划仍存续）按 UNSPECIFIED 兜底。
func masteryOf(ctx context.Context, q *sqlcdb.Queries, uid, mistakeID uuid.UUID) (commonv1.MasteryStatus, error) {
	m, err := q.GetMistakeMastery(ctx, sqlcdb.GetMistakeMasteryParams{ID: mistakeID, UserID: uid})
	if errors.Is(err, pgx.ErrNoRows) {
		return commonv1.MasteryStatus_MASTERY_STATUS_UNSPECIFIED, nil
	}
	if err != nil {
		return commonv1.MasteryStatus_MASTERY_STATUS_UNSPECIFIED, err
	}
	return masteryFromDB(m), nil
}

// masteryMapOf 批量读取掌握度（列表场景避免 N+1）；缺失错题不出现在 map 中，
// 调用点经 map 零值拿到 UNSPECIFIED。
func masteryMapOf(ctx context.Context, q *sqlcdb.Queries, uid uuid.UUID, mistakeIDs []uuid.UUID) (map[uuid.UUID]commonv1.MasteryStatus, error) {
	out := make(map[uuid.UUID]commonv1.MasteryStatus, len(mistakeIDs))
	if len(mistakeIDs) == 0 {
		return out, nil
	}
	rows, err := q.GetMistakeMasteries(ctx, sqlcdb.GetMistakeMasteriesParams{UserID: uid, Column2: mistakeIDs})
	if err != nil {
		return nil, err
	}
	for _, r := range rows {
		out[r.ID] = masteryFromDB(r.Mastery)
	}
	return out, nil
}

func planToProto(p sqlcdb.ReviewPlan, mastery commonv1.MasteryStatus) *reviewv1.ReviewPlan {
	return &reviewv1.ReviewPlan{
		Id:                    p.ID.String(),
		MistakeId:             p.MistakeID.String(),
		NextReviewAt:          timestamppb.New(p.NextReviewAt),
		IntervalDays:          p.IntervalDays,
		EaseFactor:            p.EaseFactor,
		ReviewCount:           p.ReviewCount,
		LapseCount:            p.LapseCount,
		ConsecutiveRemembered: p.ConsecutiveRemembered,
		Mastery:               mastery,
		SyncSeq:               p.SyncSeq,
	}
}
