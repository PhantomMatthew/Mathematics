package server_test

// 复习提醒入队冒烟测试（SMOKE_DATABASE_URL 启用，默认跳过）：
// 用记录型 fake ReminderPusher 验证三个触发点——
// CreatePlan 建计划、SubmitReviewLog 改期重排、mistake.confirmed 事件建计划。

import (
	"context"
	"sync"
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

// recordingPusher 记录型 ReminderPusher fake。
type recordingPusher struct {
	mu    sync.Mutex
	calls []reminderCall
}

type reminderCall struct {
	planID, userID uuid.UUID
	at             time.Time
}

func (r *recordingPusher) PushReminder(_ context.Context, planID, userID uuid.UUID, at time.Time) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.calls = append(r.calls, reminderCall{planID: planID, userID: userID, at: at})
	return nil
}

func (r *recordingPusher) Calls() []reminderCall {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := make([]reminderCall, len(r.calls))
	copy(out, r.calls)
	return out
}

// setupReminderFixture 造用户 + 学科 + 错题。
func setupReminderFixture(t *testing.T, ctx context.Context, pool *pgxpool.Pool) (uid, mistakeID uuid.UUID) {
	t.Helper()
	uid = uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "7"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	mistakeID = uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	return uid, mistakeID
}

func TestReminderPushSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid, mistakeID := setupReminderFixture(t, ctx, pool)
	fake := &recordingPusher{}
	srv := server.NewReviewServer(pool, server.WithReminderPusher(fake))
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// 1. CreatePlan → 入队一次，触发时间为计划的 next_review_at（约次日）
	plan, err := srv.CreatePlan(sctx, &reviewv1.CreatePlanRequest{MistakeId: mistakeID.String()})
	if err != nil {
		t.Fatalf("CreatePlan: %v", err)
	}
	calls := fake.Calls()
	if len(calls) != 1 {
		t.Fatalf("CreatePlan 应入队 1 次, got %d", len(calls))
	}
	if calls[0].planID.String() != plan.Id || calls[0].userID != uid {
		t.Fatalf("入队参数错误: %+v", calls[0])
	}
	if !calls[0].at.Equal(plan.NextReviewAt.AsTime()) {
		t.Fatalf("触发时间应等于 next_review_at: got %v want %v", calls[0].at, plan.NextReviewAt.AsTime())
	}

	// 2. SubmitReviewLog → 按新的 next_review_at 重排（同 plan_id 再 Push 一次）
	updated, err := srv.SubmitReviewLog(sctx, &reviewv1.SubmitReviewLogRequest{
		Id: uuid.NewString(), PlanId: plan.Id, MistakeId: mistakeID.String(),
		Grade: commonv1.ReviewGrade_REMEMBERED, ReviewedAt: timestamppb.New(time.Now()),
	})
	if err != nil {
		t.Fatalf("SubmitReviewLog: %v", err)
	}
	calls = fake.Calls()
	if len(calls) != 2 {
		t.Fatalf("SubmitReviewLog 应再入队 1 次, got %d", len(calls))
	}
	if calls[1].planID.String() != plan.Id || !calls[1].at.Equal(updated.NextReviewAt.AsTime()) {
		t.Fatalf("改期入队参数错误: %+v want at=%v", calls[1], updated.NextReviewAt.AsTime())
	}
}

func TestReminderPushOnMistakeConfirmedSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid, mistakeID := setupReminderFixture(t, ctx, pool)
	fake := &recordingPusher{}
	handler := server.NewEventHandler(pool, server.WithEventReminderPusher(fake))

	// mistake.confirmed 事件建计划 → 入队提醒
	e, err := eventbus.NewEvent(eventbus.TopicMistakeConfirmed, map[string]string{
		"mistake_id": mistakeID.String(), "user_id": uid.String(),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := handler.HandleMistakeConfirmed(ctx, e); err != nil {
		t.Fatalf("HandleMistakeConfirmed: %v", err)
	}
	calls := fake.Calls()
	if len(calls) != 1 {
		t.Fatalf("mistake.confirmed 应入队 1 次, got %d", len(calls))
	}
	if calls[0].userID != uid {
		t.Fatalf("入队 user_id 错误: %+v", calls[0])
	}
	if calls[0].at.Before(time.Now().Add(23*time.Hour)) || calls[0].at.After(time.Now().Add(25*time.Hour)) {
		t.Fatalf("首次复习应约次日: got %v", calls[0].at)
	}
}
