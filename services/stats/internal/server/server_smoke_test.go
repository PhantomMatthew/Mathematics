package server_test

// 冒烟测试：真实 Postgres 上的统计闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 造用户/知识点/错题/复习计划/复习日志 → 刷新物化视图 → 验证三个 RPC 数值。

import (
	"context"
	"fmt"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/stats/internal/server"
)

func TestStatsSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "3"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	var kp1, kp2 int64
	if err := pool.QueryRow(ctx,
		`INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, '一元二次方程', 3) RETURNING id`).Scan(&kp1); err != nil {
		t.Fatalf("insert kp1: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, '函数图象', 3) RETURNING id`).Scan(&kp2); err != nil {
		t.Fatalf("insert kp2: %v", err)
	}

	// 时钟锚定 DB 当天正午（UTC）：插入行的 created_at/reviewed_at 与 DB 的 ::date
	// 统计口径一致，避免本机时区 ±小时偏移跨过 UTC 零点造成日期漂移（凌晨运行会挂）
	var now time.Time
	if err := pool.QueryRow(ctx, `SELECT CURRENT_DATE + interval '12 hours'`).Scan(&now); err != nil {
		t.Fatal(err)
	}
	insertMistake := func(mastery string, createdAt, updatedAt time.Time, masteryChangedAt *time.Time, kpID int64) uuid.UUID {
		id := uuid.New()
		if _, err := pool.Exec(ctx,
			`INSERT INTO mistakes (id, user_id, subject_id, content, mastery, created_at, updated_at, mastery_changed_at)
			 VALUES ($1, $2, 1, '{"stem_text":"t"}', $3, $4, $5, $6)`,
			id, uid, mastery, createdAt, updatedAt, masteryChangedAt); err != nil {
			t.Fatalf("insert mistake: %v", err)
		}
		if _, err := pool.Exec(ctx,
			`INSERT INTO mistake_kps (mistake_id, kp_id, confirmed) VALUES ($1, $2, true)`, id, kpID); err != nil {
			t.Fatalf("insert mistake_kps: %v", err)
		}
		return id
	}
	// m1/m2/m3 本周新增（unmastered/reviewing）；m4 十天前建、今天达成 MASTERED（精确口径：mastery_changed_at=今天）；
	// m5 五天前建、昨天达成 MASTERED 但 updated_at=今天（反例：近似口径会虚增今日 mastered，精确口径不计）
	yesterday := now.AddDate(0, 0, -1)
	m1 := insertMistake("UNMASTERED", now, now, nil, kp1)
	m2 := insertMistake("REVIEWING", now.Add(-time.Hour), now, nil, kp1)
	insertMistake("UNMASTERED", now.Add(-2*time.Hour), now, nil, kp2)      // m3
	insertMistake("MASTERED", now.AddDate(0, 0, -10), now, &now, kp1)      // m4
	insertMistake("MASTERED", now.AddDate(0, 0, -5), now, &yesterday, kp2) // m5

	insertPlan := func(mistakeID uuid.UUID, lapse int) uuid.UUID {
		id := uuid.New()
		if _, err := pool.Exec(ctx,
			`INSERT INTO review_plans (id, user_id, mistake_id, next_review_at, lapse_count)
			 VALUES ($1, $2, $3, $4, $5)`, id, uid, mistakeID, now.AddDate(0, 0, 1), lapse); err != nil {
			t.Fatalf("insert plan: %v", err)
		}
		return id
	}
	p1 := insertPlan(m1, 2)
	p2 := insertPlan(m2, 1)

	// 复习日志：今天 1 条、昨天 2 条、前天 1 条 → 连续 3 天 streak
	logTimes := []time.Time{
		now,
		now.AddDate(0, 0, -1), now.AddDate(0, 0, -1).Add(-time.Hour),
		now.AddDate(0, 0, -2),
	}
	for i, ts := range logTimes {
		planID := p1
		if i%2 == 1 {
			planID = p2
		}
		if _, err := pool.Exec(ctx,
			`INSERT INTO review_logs (id, plan_id, user_id, mistake_id, grade, reviewed_at)
			 VALUES ($1, $2, $3, $4, 'REMEMBERED', $5)`,
			uuid.New(), planID, uid, m1, ts); err != nil {
			t.Fatalf("insert review log: %v", err)
		}
	}

	// 刷新物化视图（生产由后台 goroutine 定时执行）
	if err := server.RefreshOnce(ctx, pool); err != nil {
		t.Fatalf("refresh mv: %v", err)
	}

	srv := server.NewStatsServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// ---- GetOverview ----
	ov, err := srv.GetOverview(sctx, &statsv1.GetOverviewRequest{})
	if err != nil {
		t.Fatalf("GetOverview: %v", err)
	}
	if ov.TotalMistakes != 5 || ov.MasteredCount != 2 {
		t.Fatalf("total/mastered = %d/%d, want 5/2", ov.TotalMistakes, ov.MasteredCount)
	}
	if ov.MasteryRate != 0.4 {
		t.Fatalf("mastery_rate = %v, want 0.4", ov.MasteryRate)
	}
	if ov.StreakDays != 3 {
		t.Fatalf("streak_days = %d, want 3", ov.StreakDays)
	}
	// 本周口径与 DB 时区对齐后计期望（避免 CI 跨周界/时区抖动）
	var weekStart time.Time
	if err := pool.QueryRow(ctx, `SELECT date_trunc('week', now())`).Scan(&weekStart); err != nil {
		t.Fatal(err)
	}
	wantWeekNew, wantWeekReview := int32(0), int32(0)
	for _, ts := range []time.Time{now, now.Add(-time.Hour), now.Add(-2 * time.Hour), now.AddDate(0, 0, -10), now.AddDate(0, 0, -5)} {
		if !ts.Before(weekStart) {
			wantWeekNew++
		}
	}
	for _, ts := range logTimes {
		if !ts.Before(weekStart) {
			wantWeekReview++
		}
	}
	if ov.WeekNewCount != wantWeekNew || ov.WeekReviewCount != wantWeekReview {
		t.Fatalf("week new/review = %d/%d, want %d/%d",
			ov.WeekNewCount, ov.WeekReviewCount, wantWeekNew, wantWeekReview)
	}

	// ---- GetWeakness ----
	weak, err := srv.GetWeakness(sctx, &statsv1.GetWeaknessRequest{})
	if err != nil {
		t.Fatalf("GetWeakness: %v", err)
	}
	if len(weak.Items) != 2 {
		t.Fatalf("weakness items = %d, want 2", len(weak.Items))
	}
	// kp1: 3 错题(m1,m2,m4)、2 未掌握(m1,m2)、lapses=2+1=3 → score=2*2+3=7
	top := weak.Items[0]
	if top.KpId != kp1 || top.KpName != "一元二次方程" {
		t.Fatalf("top item = %+v, want kp1 一元二次方程", top)
	}
	if top.MistakeCount != 3 || top.UnmasteredCount != 2 || top.TotalLapses != 3 || top.WeaknessScore != 7 {
		t.Fatalf("top item values = %+v, want mistakes=3 unmastered=2 lapses=3 score=7", top)
	}
	// kp2: 2 错题(m3,m5)、1 未掌握(m3，m5 已 MASTERED)、0 lapse → score=1*2+0=2
	if weak.Items[1].KpId != kp2 || weak.Items[1].MistakeCount != 2 || weak.Items[1].UnmasteredCount != 1 || weak.Items[1].WeaknessScore != 2 {
		t.Fatalf("second item = %+v, want kp2 mistakes=2 unmastered=1 score=2", weak.Items[1])
	}
	// subject 过滤：不存在的学科 → 空
	weakFiltered, err := srv.GetWeakness(sctx, &statsv1.GetWeaknessRequest{SubjectId: 99})
	if err != nil {
		t.Fatalf("GetWeakness filtered: %v", err)
	}
	if len(weakFiltered.Items) != 0 {
		t.Fatalf("subject_id=99 应空, got %d items", len(weakFiltered.Items))
	}
	// top 上限截断
	weakCapped, err := srv.GetWeakness(sctx, &statsv1.GetWeaknessRequest{Top: 1})
	if err != nil {
		t.Fatalf("GetWeakness top=1: %v", err)
	}
	if len(weakCapped.Items) != 1 {
		t.Fatalf("top=1 应 1 条, got %d", len(weakCapped.Items))
	}

	// ---- GetTrend ----
	trend, err := srv.GetTrend(sctx, &statsv1.GetTrendRequest{Range: "week"})
	if err != nil {
		t.Fatalf("GetTrend: %v", err)
	}
	if len(trend.Points) != 7 {
		t.Fatalf("week points = %d, want 7", len(trend.Points))
	}
	byDate := map[string]*statsv1.TrendPoint{}
	for _, p := range trend.Points {
		byDate[p.Date] = p
	}
	// 日期口径对齐 DB 时区（reviewed_at::date / CURRENT_DATE 都在 DB 侧求值）
	var d0, d1, d2, d10 time.Time
	if err := pool.QueryRow(ctx,
		`SELECT CURRENT_DATE, CURRENT_DATE - 1, CURRENT_DATE - 2, CURRENT_DATE - 10`).
		Scan(&d0, &d1, &d2, &d10); err != nil {
		t.Fatal(err)
	}
	day := func(t time.Time) string { return t.Format("2006-01-02") }
	tp := byDate[day(d0)]
	if tp == nil || tp.NewMistakes != 3 || tp.Reviewed != 1 || tp.Mastered != 1 {
		t.Fatalf("today point = %+v, want new=3 reviewed=1 mastered=1（m4 今天达成；m5 updated_at=今天但昨天达成，不计）", tp)
	}
	if p := byDate[day(d1)]; p == nil || p.Reviewed != 2 || p.Mastered != 1 {
		t.Fatalf("yesterday point = %+v, want reviewed=2 mastered=1（m5 昨天达成）", p)
	}
	if p := byDate[day(d2)]; p == nil || p.Reviewed != 1 {
		t.Fatalf("2-days-ago point = %+v, want reviewed=1", p)
	}
	// month：30 个点，含 m4 十天前的创建日
	trendM, err := srv.GetTrend(sctx, &statsv1.GetTrendRequest{Range: "month"})
	if err != nil {
		t.Fatalf("GetTrend month: %v", err)
	}
	if len(trendM.Points) != 30 {
		t.Fatalf("month points = %d, want 30", len(trendM.Points))
	}
	for _, p := range trendM.Points {
		if p.Date == day(d10) && p.NewMistakes != 1 {
			t.Fatalf("m4 创建日 new_mistakes = %d, want 1", p.NewMistakes)
		}
	}
	// quarter / 非法 range
	trendQ, err := srv.GetTrend(sctx, &statsv1.GetTrendRequest{Range: "quarter"})
	if err != nil || len(trendQ.Points) != 90 {
		t.Fatalf("quarter: points=%v err=%v, want 90", len(trendQ.GetPoints()), err)
	}
	if _, err := srv.GetTrend(sctx, &statsv1.GetTrendRequest{Range: "year"}); err == nil {
		t.Fatal("range=year 应报 InvalidArgument")
	}

	fmt.Printf("stats smoke ok: overview=%+v\n", ov)
}
