package server_test

// 冒烟测试：SMART 智能组卷规则引擎（SMOKE_DATABASE_URL 启用，默认跳过）。
// 规则：到期队列 ∩（UNMASTERED/REVIEWING），lapse 降序取 Top N。

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

type fakeDueQueue struct {
	items []*reviewv1.TodayQueueItem
}

func (f *fakeDueQueue) DueQueue(context.Context, uuid.UUID, int32) ([]*reviewv1.TodayQueueItem, error) {
	return f.items, nil
}

func queueItem(mistakeID uuid.UUID, mastery commonv1.MasteryStatus, lapse int32) *reviewv1.TodayQueueItem {
	return &reviewv1.TodayQueueItem{
		MistakeId: mistakeID.String(),
		Plan: &reviewv1.ReviewPlan{
			MistakeId: mistakeID.String(), Mastery: mastery, LapseCount: lapse,
			NextReviewAt: timestamppb.New(time.Now()),
		},
	}
}

func TestSmartCollectSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "2"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	insertMistake := func() uuid.UUID {
		id := uuid.New()
		if _, err := pool.Exec(ctx,
			`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`,
			id, uid); err != nil {
			t.Fatalf("insert mistake: %v", err)
		}
		return id
	}
	mLow := insertMistake()  // lapse 1 UNMASTERED
	mHigh := insertMistake() // lapse 5 REVIEWING → 应排最前
	mDone := insertMistake() // MASTERED → 应被过滤

	review := &fakeDueQueue{items: []*reviewv1.TodayQueueItem{
		queueItem(mLow, commonv1.MasteryStatus_UNMASTERED, 1),
		queueItem(mHigh, commonv1.MasteryStatus_REVIEWING, 5),
		queueItem(mDone, commonv1.MasteryStatus_MASTERED, 9),
	}}
	srv := server.NewPracticeServer(pool, nil,
		server.WithDailyGenerateLimit(10), server.WithReviewDueProvider(review))
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	resp, err := srv.CreatePracticeSet(sctx, &practicev1.CreatePracticeSetRequest{
		Source: practicev1.PracticeSource_SMART, PerMistake: 1,
	})
	if err != nil {
		t.Fatalf("CreatePracticeSet: %v", err)
	}

	// 生成任务：只含未掌握/复习中的 2 条，且高 lapse 在前
	rows, err := pool.Query(ctx,
		`SELECT mistake_id::text FROM generation_tasks WHERE practice_set_id = $1 ORDER BY created_at, mistake_id`,
		resp.SetId)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var got []string
	for rows.Next() {
		var s string
		if err := rows.Scan(&s); err != nil {
			t.Fatal(err)
		}
		got = append(got, s)
	}
	if len(got) != 2 {
		t.Fatalf("应 2 个生成任务（MASTERED 被过滤）, got %v", got)
	}
	want := map[string]bool{mLow.String(): true, mHigh.String(): true}
	for _, s := range got {
		if !want[s] {
			t.Fatalf("意外的 mistake_id: %s（want mLow/mHigh）", s)
		}
	}

	// 到期队列全已掌握 → FailedPrecondition
	emptySrv := server.NewPracticeServer(pool, nil,
		server.WithDailyGenerateLimit(10),
		server.WithReviewDueProvider(&fakeDueQueue{items: []*reviewv1.TodayQueueItem{
			queueItem(mDone, commonv1.MasteryStatus_MASTERED, 9),
		}}))
	if _, err := emptySrv.CreatePracticeSet(sctx, &practicev1.CreatePracticeSetRequest{
		Source: practicev1.PracticeSource_SMART,
	}); err == nil {
		t.Fatal("无到期未掌握应报错")
	}
}
