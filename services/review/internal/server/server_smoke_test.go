package server_test

// 冒烟测试：真实 Postgres 上的复习闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：建计划 → 复习提交（算法推进）→ 幂等重放 → 判分回灌 → 同步下行。

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/phantommatthew/mathematics/pkg/auth"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/services/review/internal/server"
)

func TestReviewLoopSmoke(t *testing.T) {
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
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}

	srv := server.NewReviewServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// 查询 mistakes 掌握度与变化时间（精确 mastered 口径依赖 mastery_changed_at，迁移 000010）
	getMastery := func() (string, *time.Time) {
		t.Helper()
		var mastery string
		var changedAt *time.Time
		if err := pool.QueryRow(ctx,
			`SELECT mastery::text, mastery_changed_at FROM mistakes WHERE id = $1`,
			mistakeID).Scan(&mastery, &changedAt); err != nil {
			t.Fatalf("query mastery: %v", err)
		}
		return mastery, changedAt
	}

	// 1. 建计划（首次复习 = 次日）
	plan, err := srv.CreatePlan(sctx, &reviewv1.CreatePlanRequest{MistakeId: mistakeID.String()})
	if err != nil {
		t.Fatalf("CreatePlan: %v", err)
	}
	if plan.IntervalDays != 1.0 {
		t.Fatalf("初始间隔应为 1.0, got %v", plan.IntervalDays)
	}
	// 幂等：重复建计划返回同一个
	plan2, _ := srv.CreatePlan(sctx, &reviewv1.CreatePlanRequest{MistakeId: mistakeID.String()})
	if plan2.Id != plan.Id {
		t.Fatal("CreatePlan 不幂等")
	}

	// 2. 复习提交：FORGOT → 间隔重置 1.0，lapse+1
	base := time.Now().Add(-time.Minute)
	p, err := srv.SubmitReviewLog(sctx, &reviewv1.SubmitReviewLogRequest{
		Id: uuid.New().String(), PlanId: plan.Id, MistakeId: mistakeID.String(),
		Grade: commonv1.ReviewGrade_FORGOT, ReviewedAt: timestamppb.New(base),
	})
	if err != nil {
		t.Fatalf("SubmitReviewLog FORGOT: %v", err)
	}
	if p.IntervalDays != 1.0 || p.LapseCount != 1 || p.ReviewCount != 1 {
		t.Fatalf("FORGOT 后状态错误: %+v", p)
	}
	// 掌握度未变化（UNMASTERED→UNMASTERED）：mastery_changed_at 保持 NULL（不变化不更新）
	if m, changedAt := getMastery(); m != "UNMASTERED" || changedAt != nil {
		t.Fatalf("掌握度未变应不写 mastery_changed_at: mastery=%s changed_at=%v", m, changedAt)
	}

	// 3. 连续 3 次 REMEMBERED → consecutive=3（间隔 1→2.5→6.3→15.8，与测试用例 JSON 一致）
	wantIntervals := []float64{2.5, 6.3, 15.8}
	logIDs := make([]string, 3)
	for i, want := range wantIntervals {
		logIDs[i] = uuid.New().String()
		p, err = srv.SubmitReviewLog(sctx, &reviewv1.SubmitReviewLogRequest{
			Id: logIDs[i], PlanId: plan.Id, MistakeId: mistakeID.String(),
			Grade: commonv1.ReviewGrade_REMEMBERED, ReviewedAt: timestamppb.New(time.Now()),
		})
		if err != nil {
			t.Fatalf("SubmitReviewLog REMEMBERED #%d: %v", i, err)
		}
		if p.IntervalDays != want {
			t.Fatalf("第 %d 次 REMEMBERED 间隔 = %v, want %v", i+1, p.IntervalDays, want)
		}
	}
	if p.ConsecutiveRemembered != 3 {
		t.Fatalf("consecutive_remembered = %d, want 3", p.ConsecutiveRemembered)
	}
	// 连续 3 次 REMEMBERED → MASTERED：mastery 回写 mistakes，mastery_changed_at 置位
	mastery, masteredAt := getMastery()
	if mastery != "MASTERED" || masteredAt == nil {
		t.Fatalf("达成 MASTERED 后: mastery=%s changed_at=%v, want MASTERED 且非 NULL", mastery, masteredAt)
	}

	// 4. 幂等：重放第 3 条日志 → 状态不二次推进
	dup, err := srv.SubmitReviewLog(sctx, &reviewv1.SubmitReviewLogRequest{
		Id: logIDs[2], PlanId: plan.Id, MistakeId: mistakeID.String(),
		Grade: commonv1.ReviewGrade_REMEMBERED, ReviewedAt: timestamppb.New(time.Now()),
	})
	if err != nil {
		t.Fatalf("dup submit: %v", err)
	}
	if dup.ReviewCount != 4 || dup.IntervalDays != 15.8 {
		t.Fatalf("幂等重放导致状态二次推进: %+v", dup)
	}
	// 幂等重放不改变掌握度：mastery_changed_at 不变
	if m, changedAt := getMastery(); m != "MASTERED" || changedAt == nil || !changedAt.Equal(*masteredAt) {
		t.Fatalf("幂等重放不应动 mastery_changed_at: mastery=%s changed_at=%v, want %v", m, changedAt, *masteredAt)
	}

	// 5. 判分回灌：答错 → FORGOT（间隔重置、MASTERED 回退 REVIEWING）
	attemptID := uuid.New()
	p, err = srv.ApplyPracticeResult(sctx, &reviewv1.ApplyPracticeResultRequest{
		MistakeId: mistakeID.String(), IsCorrect: false, AttemptId: attemptID.String(),
	})
	if err != nil {
		t.Fatalf("ApplyPracticeResult: %v", err)
	}
	if p.IntervalDays != 1.0 || p.LapseCount != 2 {
		t.Fatalf("回灌 FORGOT 状态错误: %+v", p)
	}
	// FORGOT 阶梯回退 MASTERED→REVIEWING：mastery_changed_at 刷新（晚于达成时间）
	if m, changedAt := getMastery(); m != "REVIEWING" || changedAt == nil || !changedAt.After(*masteredAt) {
		t.Fatalf("回退后: mastery=%s changed_at=%v, want REVIEWING 且晚于 %v", m, changedAt, *masteredAt)
	}
	// 事件幂等：同一 attempt 重复回灌不二次生效
	p2, _ := srv.ApplyPracticeResult(sctx, &reviewv1.ApplyPracticeResultRequest{
		MistakeId: mistakeID.String(), IsCorrect: false, AttemptId: attemptID.String(),
	})
	if p2.LapseCount != 2 {
		t.Fatalf("回灌不幂等: lapse_count = %d", p2.LapseCount)
	}

	// 6. 同步下行：plans + logs 升序混合输出
	pull, err := srv.SyncPull(sctx, &reviewv1.SyncPullRequest{Cursor: 0, Limit: 500})
	if err != nil {
		t.Fatalf("SyncPull: %v", err)
	}
	var lastSeq int64
	var planChanges, logChanges int
	for _, ch := range pull.Changes {
		if ch.SyncSeq < lastSeq {
			t.Fatal("changes 未按 sync_seq 升序")
		}
		lastSeq = ch.SyncSeq
		switch ch.EntityType {
		case "review_plan":
			planChanges++
		case "review_log":
			logChanges++
		}
	}
	// DISTINCT ON 去重：plan 只有最新一条；log 共 4 条（3 提交 + 1 条第 3 次重放被幂等拦截，实际 3+1=4？）
	// 注意：第 4 步重放被幂等拦截未插入日志，所以日志 = 4 条提交（FORGOT + 3×REMEMBERED）
	if planChanges != 1 {
		t.Fatalf("plan 应去重为 1 条, got %d", planChanges)
	}
	if logChanges != 4 {
		t.Fatalf("log 应为 4 条, got %d", logChanges)
	}
}
