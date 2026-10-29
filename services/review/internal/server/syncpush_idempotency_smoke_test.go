package server_test

// 冒烟测试：C5 回归 ——
// ① SyncPush 幂等语义：error 结果（VALIDATION_FAILED/APPLY_FAILED）不落幂等表，
//   客户端修正后重试同一 mutation_id 可重新执行；终态重放返回 duplicate；
// ② 批次上限 200（对齐 mistake/practice）；
// ③ 判分回灌并发：RPC 补偿通道与 Kafka 事件通道并发携带同一 attempt_id 只生效一次。

import (
	"context"
	"sync"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/services/review/internal/server"
)

// setupSyncFixture 造用户 + 学科 + 错题 + 复习计划，返回 server、鉴权上下文、uid、错题与 plan id。
func setupSyncFixture(t *testing.T, ctx context.Context, pool *pgxpool.Pool, phonePrefix string) (*server.ReviewServer, context.Context, uuid.UUID, uuid.UUID, string) {
	t.Helper()
	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, phonePrefix+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	srv := server.NewReviewServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	plan, err := srv.CreatePlan(sctx, &reviewv1.CreatePlanRequest{MistakeId: mistakeID.String()})
	if err != nil {
		t.Fatalf("CreatePlan: %v", err)
	}
	return srv, sctx, uid, mistakeID, plan.Id
}

// countProcessedMutation 查幂等表中某 mutation 的记录数。
func countProcessedMutation(t *testing.T, ctx context.Context, pool *pgxpool.Pool, mutationID uuid.UUID) int {
	t.Helper()
	var n int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM processed_mutations WHERE mutation_id = $1`, mutationID).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func pushOne(t *testing.T, srv *server.ReviewServer, sctx context.Context, m *reviewv1.ReviewLogMutation) *reviewv1.MutationResult {
	t.Helper()
	resp, err := srv.SyncPush(sctx, &reviewv1.SyncPushRequest{Mutations: []*reviewv1.ReviewLogMutation{m}})
	if err != nil {
		t.Fatalf("SyncPush: %v", err)
	}
	if len(resp.Results) != 1 {
		t.Fatalf("results 应为 1 条, got %d", len(resp.Results))
	}
	return resp.Results[0]
}

func validLog(logID, planID string, mistakeID uuid.UUID) *reviewv1.SubmitReviewLogRequest {
	return &reviewv1.SubmitReviewLogRequest{
		Id: logID, PlanId: planID, MistakeId: mistakeID.String(),
		Grade:      commonv1.ReviewGrade_REMEMBERED,
		ReviewedAt: timestamppb.Now(),
	}
}

func TestSyncPushIdempotencySmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	srv, sctx, _, mistakeID, planID := setupSyncFixture(t, ctx, pool, "7")

	getReviewCount := func() int32 {
		t.Helper()
		var n int32
		if err := pool.QueryRow(ctx,
			`SELECT review_count FROM review_plans WHERE id = $1`, planID).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}

	// 1. APPLY_FAILED（plan_id 不存在，日志 FK 违规）：error 结果不落幂等表、业务无写入
	m1 := uuid.New()
	r := pushOne(t, srv, sctx, &reviewv1.ReviewLogMutation{
		MutationId: m1.String(),
		Log:        validLog(uuid.New().String(), uuid.New().String(), mistakeID),
	})
	if r.Status != "error" || r.Code != "APPLY_FAILED" {
		t.Fatalf("应 APPLY_FAILED, got %+v", r)
	}
	if n := countProcessedMutation(t, ctx, pool, m1); n != 0 {
		t.Fatalf("APPLY_FAILED 不应落幂等表, got %d 条", n)
	}
	if n := getReviewCount(); n != 0 {
		t.Fatalf("失败 mutation 不应推进计划, review_count = %d", n)
	}

	// 2. 客户端修正后同一 mutation_id 重试：可重新执行并 applied（修复前会被 duplicate 拦截吞掉）
	r = pushOne(t, srv, sctx, &reviewv1.ReviewLogMutation{
		MutationId: m1.String(),
		Log:        validLog(uuid.New().String(), planID, mistakeID),
	})
	if r.Status != "applied" || r.SyncSeq == 0 {
		t.Fatalf("修正重试应 applied, got %+v", r)
	}
	if n := countProcessedMutation(t, ctx, pool, m1); n != 1 {
		t.Fatalf("applied 应落幂等表, got %d 条", n)
	}
	if n := getReviewCount(); n != 1 {
		t.Fatalf("重试后 review_count = %d, want 1", n)
	}
	appliedSeq := r.SyncSeq

	// 3. 终态重放：返回 duplicate 且携带首次 sync_seq，不二次推进
	r = pushOne(t, srv, sctx, &reviewv1.ReviewLogMutation{
		MutationId: m1.String(),
		Log:        validLog(uuid.New().String(), planID, mistakeID),
	})
	if r.Status != "duplicate" || r.SyncSeq != appliedSeq {
		t.Fatalf("重放应 duplicate 且带首次 sync_seq, got %+v", r)
	}
	if n := getReviewCount(); n != 1 {
		t.Fatalf("重放不应二次推进, review_count = %d", n)
	}

	// 4. VALIDATION_FAILED（log.id 畸形）：不落幂等表，修正后同 mutation_id 可恢复
	m2 := uuid.New()
	badLog := validLog("not-a-uuid", planID, mistakeID)
	r = pushOne(t, srv, sctx, &reviewv1.ReviewLogMutation{MutationId: m2.String(), Log: badLog})
	if r.Status != "error" || r.Code != "VALIDATION_FAILED" {
		t.Fatalf("应 VALIDATION_FAILED, got %+v", r)
	}
	if n := countProcessedMutation(t, ctx, pool, m2); n != 0 {
		t.Fatalf("VALIDATION_FAILED 不应落幂等表, got %d 条", n)
	}
	r = pushOne(t, srv, sctx, &reviewv1.ReviewLogMutation{
		MutationId: m2.String(),
		Log:        validLog(uuid.New().String(), planID, mistakeID),
	})
	if r.Status != "applied" {
		t.Fatalf("修正重试应 applied, got %+v", r)
	}
	if n := getReviewCount(); n != 2 {
		t.Fatalf("第二次 applied 后 review_count = %d, want 2", n)
	}

	// 5. mutation_id 本身畸形：VALIDATION_FAILED，不panic、不污染幂等表
	r = pushOne(t, srv, sctx, &reviewv1.ReviewLogMutation{
		MutationId: "bad-mutation-id",
		Log:        validLog(uuid.New().String(), planID, mistakeID),
	})
	if r.Status != "error" || r.Code != "VALIDATION_FAILED" || r.MutationId != "bad-mutation-id" {
		t.Fatalf("畸形 mutation_id 应 VALIDATION_FAILED, got %+v", r)
	}
}

func TestSyncPushBatchLimitSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	srv := server.NewReviewServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uuid.New()})

	mutations := make([]*reviewv1.ReviewLogMutation, 201)
	for i := range mutations {
		mutations[i] = &reviewv1.ReviewLogMutation{MutationId: uuid.New().String()}
	}
	_, err = srv.SyncPush(sctx, &reviewv1.SyncPushRequest{Mutations: mutations})
	if status.Code(err) != codes.ResourceExhausted {
		t.Fatalf("201 条应 ResourceExhausted, got %v", err)
	}
}

func TestApplyPracticeResultConcurrentSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	srv, sctx, uid, mistakeID, planID := setupSyncFixture(t, ctx, pool, "8")
	h := server.NewEventHandler(pool)

	// RPC 补偿通道与 Kafka 事件通道并发携带同一 attempt_id（各 4 路）
	attemptID := uuid.New()
	gradedEv := newEvent(t, eventbus.TopicPracticeGraded, map[string]any{
		"mistake_id": mistakeID.String(), "user_id": uid.String(),
		"is_correct": true, "attempt_id": attemptID.String(),
	})
	const workers = 8
	start := make(chan struct{})
	errs := make([]error, workers)
	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			<-start
			if i%2 == 0 {
				_, errs[i] = srv.ApplyPracticeResult(sctx, &reviewv1.ApplyPracticeResultRequest{
					MistakeId: mistakeID.String(), IsCorrect: true, AttemptId: attemptID.String(),
				})
			} else {
				errs[i] = h.HandlePracticeGraded(ctx, gradedEv)
			}
		}(i)
	}
	close(start)
	wg.Wait()
	for i, err := range errs {
		if err != nil {
			t.Fatalf("goroutine %d 回灌失败: %v", i, err)
		}
	}

	// 并发双通道只生效一次：review_count=1、间隔 1.0→2.5、mastery 只推进到 REVIEWING
	var reviewCount, lapseCount int32
	var interval float64
	if err := pool.QueryRow(ctx,
		`SELECT review_count, lapse_count, interval_days FROM review_plans WHERE id = $1`,
		planID).Scan(&reviewCount, &lapseCount, &interval); err != nil {
		t.Fatal(err)
	}
	if reviewCount != 1 || interval != 2.5 {
		t.Fatalf("并发回灌应只推进一次: review_count=%d interval=%v lapse=%d", reviewCount, interval, lapseCount)
	}
	var mastery string
	if err := pool.QueryRow(ctx,
		`SELECT mastery::text FROM mistakes WHERE id = $1`, mistakeID).Scan(&mastery); err != nil {
		t.Fatal(err)
	}
	if mastery != "REVIEWING" {
		t.Fatalf("mastery = %s, want REVIEWING（只迁移一次）", mastery)
	}
	var n int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM processed_events WHERE event_id = $1`, attemptID).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 1 {
		t.Fatalf("去重键应只有 1 条, got %d", n)
	}
}
