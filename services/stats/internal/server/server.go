// Package server 实现 StatsService gRPC 接口。
// 只读跨服务表（mistakes / review_plans / review_logs / mv_kp_weakness），
// 数据归属例外见 ARCHITECTURE.md §5.1。
package server

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/stats/internal/repo/sqlcdb"
)

const (
	defaultWeaknessTop = 8
	maxWeaknessTop     = 20
)

// trendRangeDays GetTrend range 参数 → 天数窗口（含今天）。
var trendRangeDays = map[string]int32{
	"week":    7,
	"month":   30,
	"quarter": 90,
}

type StatsServer struct {
	statsv1.UnimplementedStatsServiceServer
	pool *pgxpool.Pool
}

func NewStatsServer(pool *pgxpool.Pool) *StatsServer {
	return &StatsServer{pool: pool}
}

// GetOverview 总览：错题总数、已掌握数、掌握率、连续复习天数、本周新增/复习数。
func (s *StatsServer) GetOverview(ctx context.Context, _ *statsv1.GetOverviewRequest) (*statsv1.Overview, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)

	counts, err := q.GetOverviewCounts(ctx, uid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "overview counts: %v", err)
	}
	weekReviews, err := q.GetWeekReviewCount(ctx, uid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "week review count: %v", err)
	}
	streak, err := q.GetReviewStreak(ctx, uid)
	if errors.Is(err, pgx.ErrNoRows) {
		streak = 0 // 无任何复习记录
	} else if err != nil {
		return nil, status.Errorf(codes.Internal, "review streak: %v", err)
	}

	ov := &statsv1.Overview{
		TotalMistakes:   counts.TotalMistakes,
		MasteredCount:   counts.MasteredCount,
		StreakDays:      streak,
		WeekNewCount:    counts.WeekNewCount,
		WeekReviewCount: weekReviews,
	}
	if counts.TotalMistakes > 0 {
		ov.MasteryRate = float64(counts.MasteredCount) / float64(counts.TotalMistakes)
	}
	return ov, nil
}

// GetWeakness 薄弱知识点榜：weakness_score 降序，top 默认 8 上限 20，可按 subject_id 过滤。
// 数据来自 mv_kp_weakness 物化视图，新鲜度取决于刷新调度（STATS_REFRESH_INTERVAL）。
func (s *StatsServer) GetWeakness(ctx context.Context, req *statsv1.GetWeaknessRequest) (*statsv1.GetWeaknessResponse, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	top := req.Top
	if top <= 0 {
		top = defaultWeaknessTop
	}
	if top > maxWeaknessTop {
		top = maxWeaknessTop
	}

	rows, err := sqlcdb.New(s.pool).ListKpWeakness(ctx, sqlcdb.ListKpWeaknessParams{
		UserID:  uid,
		Column2: int16(req.SubjectId),
		Limit:   top,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list weakness: %v", err)
	}
	resp := &statsv1.GetWeaknessResponse{Items: make([]*statsv1.WeaknessItem, 0, len(rows))}
	for _, r := range rows {
		resp.Items = append(resp.Items, &statsv1.WeaknessItem{
			KpId:            r.KpID,
			KpName:          r.KpName,
			MistakeCount:    r.MistakeCount,
			UnmasteredCount: r.UnmasteredCount,
			TotalLapses:     r.TotalLapses,
			WeaknessScore:   r.WeaknessScore,
		})
	}
	return resp, nil
}

// GetTrend 按日聚合趋势：range = week(7d) / month(30d) / quarter(90d)。
// mastered 列为近似口径（当前 MASTERED 且 updated_at 当日），见 stats.sql 注释。
func (s *StatsServer) GetTrend(ctx context.Context, req *statsv1.GetTrendRequest) (*statsv1.GetTrendResponse, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	r := req.Range
	if r == "" {
		r = "week"
	}
	days, ok := trendRangeDays[r]
	if !ok {
		return nil, status.Errorf(codes.InvalidArgument, "invalid range %q: want week|month|quarter", req.Range)
	}

	rows, err := sqlcdb.New(s.pool).GetDailyTrend(ctx, sqlcdb.GetDailyTrendParams{
		UserID:  uid,
		Column2: days,
		Column3: int16(req.SubjectId),
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "daily trend: %v", err)
	}
	resp := &statsv1.GetTrendResponse{Points: make([]*statsv1.TrendPoint, 0, len(rows))}
	for _, row := range rows {
		resp.Points = append(resp.Points, &statsv1.TrendPoint{
			Date:        row.Day.Time.Format(time.DateOnly),
			NewMistakes: row.NewMistakes,
			Reviewed:    row.Reviewed,
			Mastered:    row.Mastered,
		})
	}
	return resp, nil
}
