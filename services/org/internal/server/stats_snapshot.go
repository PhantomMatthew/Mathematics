package server

import (
	"context"
	"encoding/json"
	"fmt"
	"time"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

// statsPayload 快照里只存「已发布」的数字（取整/抑制之后），不存任何更精确的原始值。
type statsPayload struct {
	Config           string      `json:"config"`
	StudentCount     int32       `json:"student_count"`
	TotalMistakes    int32       `json:"total_mistakes"`
	Unmastered       int32       `json:"unmastered"`
	NewMistakes      int32       `json:"new_mistakes"`
	MasteredInWindow int32       `json:"mastered_in_window"`
	ReviewsDone      int32       `json:"reviews_done"`
	StudentsReviewed int32       `json:"students_reviewed"`
	Overdue          int32       `json:"overdue"`
	Suppressed       bool        `json:"suppressed"`
	Rounded          bool        `json:"rounded"`
	Rate             float64     `json:"rate"`
	Kps              []statsKpJS `json:"kps"`
}

type statsKpJS struct {
	KpID             int64   `json:"kp_id"`
	KpName           string  `json:"kp_name"`
	StudentsAffected int32   `json:"students_affected"`
	MistakeCount     int32   `json:"mistake_count"`
	UnmasteredCount  int32   `json:"unmastered_count"`
	TotalLapses      int64   `json:"total_lapses"`
	WeaknessScore    float64 `json:"weakness_score"`
}

const snapshotKpDepth = 30

func (s *OrgServer) statsConfigFingerprint() string {
	return fmt.Sprintf("c%d/t%d/b%d/s%d", s.minCohort, s.minTenureDays, s.roundBelow, s.roundStep)
}

// loadOrBuildStats 返回班级统计快照；过期时在咨询锁下重算，保证同一班级并发请求看到同一份冻结结果。
func (s *OrgServer) loadOrBuildStats(ctx context.Context, classID uuid.UUID, days int32, subject int16) (*statsPayload, time.Time, error) {
	now := time.Now()
	read := func(q *sqlcdb.Queries) (*statsPayload, time.Time, bool) {
		row, err := q.GetClassStatsSnapshot(ctx, sqlcdb.GetClassStatsSnapshotParams{ClassID: classID, WindowDays: days, SubjectID: subject})
		if err != nil || !snapshotFresh(row.SnapshotAt, now, s.snapshotTTL) {
			return nil, time.Time{}, false
		}
		var p statsPayload
		if json.Unmarshal(row.Payload, &p) != nil || p.Config != s.statsConfigFingerprint() {
			return nil, time.Time{}, false
		}
		return &p, row.SnapshotAt, true
	}
	if p, at, ok := read(sqlcdb.New(s.pool)); ok {
		return p, at, nil
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, time.Time{}, errInternal("begin", err)
	}
	defer tx.Rollback(ctx) //nolint:errcheck
	key := fmt.Sprintf("class_stats:%s:%d:%d", classID, days, subject)
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1, 0))`, key); err != nil {
		return nil, time.Time{}, errInternal("stats lock", err)
	}
	q := sqlcdb.New(tx)
	if p, at, ok := read(q); ok {
		return p, at, nil
	}
	p, err := s.buildStats(ctx, q, classID, days, subject, now)
	if err != nil {
		return nil, time.Time{}, err
	}
	raw, _ := json.Marshal(p)
	if err := q.UpsertClassStatsSnapshot(ctx, sqlcdb.UpsertClassStatsSnapshotParams{ClassID: classID, WindowDays: days, SubjectID: subject, SnapshotAt: now, Payload: raw}); err != nil {
		return nil, time.Time{}, errInternal("save snapshot", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, time.Time{}, errInternal("commit", err)
	}
	return p, now, nil
}

func (s *OrgServer) buildStats(ctx context.Context, q *sqlcdb.Queries, classID uuid.UUID, days int32, subject int16, now time.Time) (*statsPayload, error) {
	since := now.AddDate(0, 0, -int(days))
	cutoff := tenureCutoff(now, s.minTenureDays)
	students, err := q.CountClassStatsStudents(ctx, sqlcdb.CountClassStatsStudentsParams{ClassID: classID, Column2: cutoff})
	if err != nil {
		return nil, errInternal("count students", err)
	}
	mt, err := q.GetClassMistakeTotals(ctx, sqlcdb.GetClassMistakeTotalsParams{ClassID: classID, CreatedAt: since, Column3: subject, Column4: cutoff})
	if err != nil {
		return nil, errInternal("mistake totals", err)
	}
	rt, err := q.GetClassReviewTotals(ctx, sqlcdb.GetClassReviewTotalsParams{ClassID: classID, ReviewedAt: since, Column3: subject, Column4: cutoff})
	if err != nil {
		return nil, errInternal("review totals", err)
	}
	overdue, err := q.GetClassOverdueReviews(ctx, sqlcdb.GetClassOverdueReviewsParams{ClassID: classID, Column2: subject, Column3: cutoff})
	if err != nil {
		return nil, errInternal("overdue reviews", err)
	}
	p := &statsPayload{
		Config: s.statsConfigFingerprint(), StudentCount: students,
		TotalMistakes: mt.TotalMistakes, Unmastered: mt.UnmasteredMistakes, NewMistakes: mt.NewMistakes,
		MasteredInWindow: mt.MasteredInWindow, ReviewsDone: rt.ReviewsDone, Overdue: overdue,
		Suppressed: int(students) < s.minCohort, Kps: []statsKpJS{},
	}
	if p.Suppressed {
		// 小班：「几个学生复习过」几乎等于逐人信息，一并抑制，仅保留班级总量
		return p, nil
	}
	p.Rounded = shouldRound(int(students), s.roundBelow, s.roundStep)
	reviewed := int(rt.StudentsReviewed)
	if p.Rounded {
		reviewed = roundCount(reviewed, s.roundStep)
		if reviewed > int(students) && int(students) > 0 {
			reviewed = int(students)
		}
	}
	p.StudentsReviewed = int32(reviewed)
	if students > 0 {
		p.Rate = float64(reviewed) / float64(students)
		if p.Rate > 1 {
			p.Rate = 1
		}
	}
	kps, err := q.ListClassKpWeakness(ctx, sqlcdb.ListClassKpWeaknessParams{ClassID: classID, Column2: subject, Limit: snapshotKpDepth, Column4: int32(s.minCohort), Column5: cutoff})
	if err != nil {
		return nil, errInternal("kp weakness", err)
	}
	for _, k := range kps {
		affected := int(k.StudentsAffected)
		if p.Rounded {
			affected = roundCount(affected, s.roundStep)
			if affected == 0 {
				continue
			}
		}
		p.Kps = append(p.Kps, statsKpJS{
			KpID: k.KpID, KpName: k.KpName, StudentsAffected: int32(affected), MistakeCount: k.MistakeCount,
			UnmasteredCount: k.UnmasteredCount, TotalLapses: k.TotalLapses, WeaknessScore: k.WeaknessScore,
		})
	}
	return p, nil
}
