package server_test

// 冒烟测试：ReviewPlan.mastery 冗余字段填充（C1 回归）。
// mastery 权威值在 mistakes.mastery，plan 无该列；planToProto 必须经 mistakes 表回填，
// 否则 practice 智能组卷「到期未掌握」过滤全部落空。

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/phantommatthew/mathematics/pkg/auth"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/services/review/internal/server"
)

func TestPlanMasterySmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "5"+uid.String()[:10]); err != nil {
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

	// 1. CreatePlan 回包即带 mastery（新错题 = UNMASTERED）
	plan, err := srv.CreatePlan(sctx, &reviewv1.CreatePlanRequest{MistakeId: mistakeID.String()})
	if err != nil {
		t.Fatalf("CreatePlan: %v", err)
	}
	if plan.Mastery != commonv1.MasteryStatus_UNMASTERED {
		t.Fatalf("CreatePlan mastery = %v, want UNMASTERED", plan.Mastery)
	}

	// 2. GetTodayQueue：计划置为到期后，队列项 mastery 非 UNSPECIFIED（practice 过滤依赖）
	if _, err := pool.Exec(ctx,
		`UPDATE review_plans SET next_review_at = now() - interval '1 hour' WHERE id = $1`,
		plan.Id); err != nil {
		t.Fatalf("force due: %v", err)
	}
	queue, err := srv.GetTodayQueue(sctx, &reviewv1.GetTodayQueueRequest{Limit: 10})
	if err != nil {
		t.Fatalf("GetTodayQueue: %v", err)
	}
	var found *reviewv1.TodayQueueItem
	for _, it := range queue.Items {
		if it.Plan.Id == plan.Id {
			found = it
		}
	}
	if found == nil {
		t.Fatal("到期计划未出现在今日队列")
	}
	if found.Plan.Mastery == commonv1.MasteryStatus_MASTERY_STATUS_UNSPECIFIED {
		t.Fatal("GetTodayQueue 返回的 mastery 为 UNSPECIFIED（C1 断链回归）")
	}
	if found.Plan.Mastery != commonv1.MasteryStatus_UNMASTERED {
		t.Fatalf("队列 mastery = %v, want UNMASTERED", found.Plan.Mastery)
	}

	// 3. SubmitReviewLog 回包 mastery 跟随算法迁移（UNMASTERED --REMEMBERED--> REVIEWING）
	p, err := srv.SubmitReviewLog(sctx, &reviewv1.SubmitReviewLogRequest{
		Id: uuid.New().String(), PlanId: plan.Id, MistakeId: mistakeID.String(),
		Grade:      commonv1.ReviewGrade_REMEMBERED,
		ReviewedAt: timestamppb.Now(),
	})
	if err != nil {
		t.Fatalf("SubmitReviewLog: %v", err)
	}
	if p.Mastery != commonv1.MasteryStatus_REVIEWING {
		t.Fatalf("SubmitReviewLog mastery = %v, want REVIEWING", p.Mastery)
	}
}
