package server_test

// 事件接入冒烟测试（SMOKE_DATABASE_URL 启用，默认跳过）：
// mistake.confirmed → 建计划（幂等）；practice.graded → 回灌（attempt_id 去重）；
// SubmitReviewLog → 同事务 outbox 落 review.completed。

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/services/review/internal/server"
)

// setupEventFixture 造用户 + 学科 + 错题，返回 handler 与上下文。
func setupEventFixture(t *testing.T, ctx context.Context, pool *pgxpool.Pool) (*server.EventHandler, uuid.UUID, uuid.UUID) {
	t.Helper()
	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "3"+uid.String()[:10]); err != nil {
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
	return server.NewEventHandler(pool), uid, mistakeID
}

func newEvent(t *testing.T, eventType string, payload any) eventbus.Event {
	t.Helper()
	raw, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	return eventbus.Event{ID: uuid.NewString(), Type: eventType, OccurredAt: time.Now(), Payload: raw}
}

func countPlans(t *testing.T, ctx context.Context, pool *pgxpool.Pool, uid, mistakeID uuid.UUID) int {
	t.Helper()
	var n int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM review_plans WHERE user_id = $1 AND mistake_id = $2`,
		uid, mistakeID).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func TestMistakeConfirmedSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	h, uid, mistakeID := setupEventFixture(t, ctx, pool)

	// 缺 user_id：返回错误让事件重试（等待 mistake-svc 在 payload 中补 user_id）
	noUID := newEvent(t, eventbus.TopicMistakeConfirmed, map[string]string{"mistake_id": mistakeID.String()})
	if err := h.HandleMistakeConfirmed(ctx, noUID); err == nil {
		t.Fatal("payload 缺 user_id 应返回错误（重试）")
	}
	if n := countPlans(t, ctx, pool, uid, mistakeID); n != 0 {
		t.Fatalf("缺 user_id 不应建计划, got %d", n)
	}

	// 正常消费：建计划（首次复习 = 次日，间隔 1 天）
	ev := newEvent(t, eventbus.TopicMistakeConfirmed, map[string]string{
		"mistake_id": mistakeID.String(), "user_id": uid.String(),
	})
	if err := h.HandleMistakeConfirmed(ctx, ev); err != nil {
		t.Fatalf("HandleMistakeConfirmed: %v", err)
	}
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	srv := server.NewReviewServer(pool)
	plan, err := srv.GetPlanByMistake(sctx, &reviewv1.GetPlanByMistakeRequest{MistakeId: mistakeID.String()})
	if err != nil {
		t.Fatalf("plan 未创建: %v", err)
	}
	if plan.IntervalDays != 1.0 {
		t.Fatalf("初始间隔应为 1.0, got %v", plan.IntervalDays)
	}

	// 幂等：重投同一事件（同 event_id）不产生第二个计划
	if err := h.HandleMistakeConfirmed(ctx, ev); err != nil {
		t.Fatalf("重投应成功（幂等）: %v", err)
	}
	// 不同 event_id 同一错题重发：计划唯一键兜底，仍只有一个计划
	ev2 := newEvent(t, eventbus.TopicMistakeConfirmed, map[string]string{
		"mistake_id": mistakeID.String(), "user_id": uid.String(),
	})
	if err := h.HandleMistakeConfirmed(ctx, ev2); err != nil {
		t.Fatalf("重发应成功: %v", err)
	}
	if n := countPlans(t, ctx, pool, uid, mistakeID); n != 1 {
		t.Fatalf("计划应唯一, got %d", n)
	}
}

func TestPracticeGradedSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	h, uid, mistakeID := setupEventFixture(t, ctx, pool)

	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	srv := server.NewReviewServer(pool)
	if _, err := srv.CreatePlan(sctx, &reviewv1.CreatePlanRequest{MistakeId: mistakeID.String()}); err != nil {
		t.Fatalf("CreatePlan: %v", err)
	}

	// 答对 → REMEMBERED：间隔 1.0 → 2.5，review_count=1，consecutive=1
	attemptID := uuid.New()
	ev := newEvent(t, eventbus.TopicPracticeGraded, map[string]any{
		"mistake_id": mistakeID.String(), "user_id": uid.String(),
		"is_correct": true, "attempt_id": attemptID.String(),
	})
	if err := h.HandlePracticeGraded(ctx, ev); err != nil {
		t.Fatalf("HandlePracticeGraded: %v", err)
	}
	plan, err := srv.GetPlanByMistake(sctx, &reviewv1.GetPlanByMistakeRequest{MistakeId: mistakeID.String()})
	if err != nil {
		t.Fatal(err)
	}
	if plan.IntervalDays != 2.5 || plan.ReviewCount != 1 || plan.ConsecutiveRemembered != 1 {
		t.Fatalf("答对回灌状态错误: %+v", plan)
	}

	// 幂等：同一 attempt_id 重投（即使换了 event_id）不二次推进
	evDup := newEvent(t, eventbus.TopicPracticeGraded, map[string]any{
		"mistake_id": mistakeID.String(), "user_id": uid.String(),
		"is_correct": true, "attempt_id": attemptID.String(),
	})
	if err := h.HandlePracticeGraded(ctx, evDup); err != nil {
		t.Fatalf("重投应成功（幂等）: %v", err)
	}
	plan, _ = srv.GetPlanByMistake(sctx, &reviewv1.GetPlanByMistakeRequest{MistakeId: mistakeID.String()})
	if plan.ReviewCount != 1 || plan.IntervalDays != 2.5 {
		t.Fatalf("attempt 去重失败，状态二次推进: %+v", plan)
	}

	// 答错 → FORGOT：间隔重置 1.0，lapse+1
	evWrong := newEvent(t, eventbus.TopicPracticeGraded, map[string]any{
		"mistake_id": mistakeID.String(), "user_id": uid.String(),
		"is_correct": false, "attempt_id": uuid.New().String(),
	})
	if err := h.HandlePracticeGraded(ctx, evWrong); err != nil {
		t.Fatalf("HandlePracticeGraded wrong: %v", err)
	}
	plan, _ = srv.GetPlanByMistake(sctx, &reviewv1.GetPlanByMistakeRequest{MistakeId: mistakeID.String()})
	if plan.IntervalDays != 1.0 || plan.LapseCount != 1 {
		t.Fatalf("答错回灌状态错误: %+v", plan)
	}
}

func TestReviewCompletedOutboxSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	_, uid, mistakeID := setupEventFixture(t, ctx, pool)

	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	srv := server.NewReviewServer(pool)
	plan, err := srv.CreatePlan(sctx, &reviewv1.CreatePlanRequest{MistakeId: mistakeID.String()})
	if err != nil {
		t.Fatalf("CreatePlan: %v", err)
	}
	if _, err := srv.SubmitReviewLog(sctx, &reviewv1.SubmitReviewLogRequest{
		Id: uuid.New().String(), PlanId: plan.Id, MistakeId: mistakeID.String(),
		Grade: commonv1.ReviewGrade_REMEMBERED, ReviewedAt: timestamppb.Now(),
	}); err != nil {
		t.Fatalf("SubmitReviewLog: %v", err)
	}

	// 同事务 outbox：review.completed 已落表且载荷完整
	var payload []byte
	err = pool.QueryRow(ctx,
		`SELECT payload FROM outbox_events
		 WHERE event_type = 'review.completed'
		 ORDER BY occurred_at DESC LIMIT 1`).Scan(&payload)
	if err != nil {
		t.Fatalf("outbox 无 review.completed: %v", err)
	}
	var p struct {
		UserID    string `json:"user_id"`
		MistakeID string `json:"mistake_id"`
		PlanID    string `json:"plan_id"`
		Grade     string `json:"grade"`
	}
	if err := json.Unmarshal(payload, &p); err != nil {
		t.Fatalf("payload 解析: %v", err)
	}
	if p.UserID != uid.String() || p.MistakeID != mistakeID.String() || p.PlanID != plan.Id || p.Grade != "REMEMBERED" {
		t.Fatalf("payload 不符: %s", payload)
	}
}

func TestPracticeGradedPartialCreditSmoke(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	h, uid, mistakeID := setupEventFixture(t, ctx, pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	srv := server.NewReviewServer(pool)
	if _, err := srv.CreatePlan(sctx, &reviewv1.CreatePlanRequest{MistakeId: mistakeID.String()}); err != nil {
		t.Fatal(err)
	}
	send := func(ratio float64, attempt uuid.UUID) {
		t.Helper()
		ev := newEvent(t, eventbus.TopicPracticeGraded, map[string]any{
			"mistake_id": mistakeID.String(), "user_id": uid.String(),
			"is_correct": false, "score_ratio": ratio, "attempt_id": attempt.String(),
		})
		if err := h.HandlePracticeGraded(ctx, ev); err != nil {
			t.Fatal(err)
		}
	}
	// 0.7 ≥ 默认阈值 0.6：is_correct=false 仍按 REMEMBERED 推进；重投幂等
	passed := uuid.New()
	send(0.7, passed)
	send(0.7, passed)
	plan, _ := srv.GetPlanByMistake(sctx, &reviewv1.GetPlanByMistakeRequest{MistakeId: mistakeID.String()})
	if plan.IntervalDays != 2.5 || plan.ReviewCount != 1 || plan.LapseCount != 0 {
		t.Fatalf("部分分过关应按 REMEMBERED 回灌且幂等: %+v", plan)
	}
	// 0.3 低于阈值 → FORGOT
	send(0.3, uuid.New())
	plan, _ = srv.GetPlanByMistake(sctx, &reviewv1.GetPlanByMistakeRequest{MistakeId: mistakeID.String()})
	if plan.IntervalDays != 1.0 || plan.LapseCount != 1 {
		t.Fatalf("低于阈值应按 FORGOT: %+v", plan)
	}
}
