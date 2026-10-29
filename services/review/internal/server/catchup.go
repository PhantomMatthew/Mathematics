// 漏复习补偿：长期逾期（超过 Grace）的复习计划被分摊进「每日补课窗口」，
// 避免积压把今日队列撑爆、用户整体放弃。只改 next_review_at，不动 SRS 状态
// （间隔/难度系数/遗忘次数），也不写复习日志；UPDATE 触发 trg_review_plans_seq 刷新 sync_seq，
// 变更经 review_data 下行。幂等：被改期的计划不再逾期，重复运行不再改动。
package server

import (
	"context"
	"fmt"
	"log"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/pgjob"
)

const catchUpLockKey int64 = 7311004

type CatchUpConfig struct {
	Grace      time.Duration // 逾期超过该时长视为漏复习（默认 3 天）
	DailyCap   int           // 每用户每天（含自然到期）最多承载的计划数（默认 10）
	WindowDays int           // 补课窗口天数，今天起算（默认 7）
	UserBatch  int           // 每页处理用户数
}

func (c CatchUpConfig) withDefaults() CatchUpConfig {
	if c.Grace <= 0 {
		c.Grace = 3 * 24 * time.Hour
	}
	if c.DailyCap <= 0 {
		c.DailyCap = 10
	}
	if c.WindowDays <= 0 {
		c.WindowDays = 7
	}
	if c.UserBatch <= 0 {
		c.UserBatch = 100
	}
	return c
}

type missedPlan struct {
	ID uuid.UUID
}

type catchUpMove struct {
	PlanID uuid.UUID
	At     time.Time
}

// planCatchUp 纯函数：按逾期从久到近（入参顺序）把计划依次放进第一个未满的日槽。
// load[d] 为第 d 天（0=今天）已有负载。窗口放满时剩余计划保持原状留待后续轮次，保证有界。
// 今天的槽取 now（立即到期），其后取各天 UTC 零点。
func planCatchUp(now time.Time, missed []missedPlan, load []int, dailyCap int) []catchUpMove {
	dayStart := now.UTC().Truncate(24 * time.Hour)
	var moves []catchUpMove
	day := 0
	for _, p := range missed {
		for day < len(load) && load[day] >= dailyCap {
			day++
		}
		if day >= len(load) {
			break
		}
		at := dayStart.Add(time.Duration(day) * 24 * time.Hour)
		if day == 0 {
			at = now
		}
		moves = append(moves, catchUpMove{PlanID: p.ID, At: at})
		load[day]++
	}
	return moves
}

// StartCatchUp 周期运行（多实例只有拿到咨询锁者执行）。
func StartCatchUp(ctx context.Context, pool *pgxpool.Pool, cfg CatchUpConfig, interval time.Duration, pusher ReminderPusher) {
	cfg = cfg.withDefaults()
	log.Printf("漏复习补偿已启用 grace=%s daily_cap=%d window=%dd interval=%s", cfg.Grace, cfg.DailyCap, cfg.WindowDays, interval)
	go pgjob.Loop(ctx, "review-catchup", pool, catchUpLockKey, interval, func(ctx context.Context) error {
		n, err := RunCatchUp(ctx, pool, cfg, time.Now(), pusher)
		if n > 0 {
			log.Printf("漏复习补偿：改期 %d 个计划", n)
		}
		return err
	})
}

// RunCatchUp 执行一轮补偿，返回改期计划数。
func RunCatchUp(ctx context.Context, pool *pgxpool.Pool, cfg CatchUpConfig, now time.Time, pusher ReminderPusher) (int, error) {
	cfg = cfg.withDefaults()
	missedBefore := now.Add(-cfg.Grace)
	total := 0
	after := uuid.Nil
	for {
		rows, err := pool.Query(ctx,
			`SELECT DISTINCT rp.user_id FROM review_plans rp
			 JOIN mistakes m ON m.id = rp.mistake_id AND m.deleted_at IS NULL AND m.archived_at IS NULL
			 WHERE rp.next_review_at < $1 AND rp.user_id > $2
			 ORDER BY rp.user_id LIMIT $3`, missedBefore, after, cfg.UserBatch)
		if err != nil {
			return total, err
		}
		var users []uuid.UUID
		for rows.Next() {
			var u uuid.UUID
			if err := rows.Scan(&u); err != nil {
				rows.Close()
				return total, err
			}
			users = append(users, u)
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return total, err
		}
		if len(users) == 0 {
			return total, nil
		}
		for _, u := range users {
			moves, err := catchUpUser(ctx, pool, cfg, u, now, missedBefore)
			if err != nil {
				return total, fmt.Errorf("user %s: %w", u, err)
			}
			total += len(moves)
			for _, m := range moves {
				pushReminder(ctx, pusher, m.PlanID, u, m.At)
			}
			after = u
		}
	}
}

func catchUpUser(ctx context.Context, pool *pgxpool.Pool, cfg CatchUpConfig, uid uuid.UUID, now, missedBefore time.Time) ([]catchUpMove, error) {
	tx, err := pool.Begin(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback(ctx)

	// SKIP LOCKED：正在被复习提交/判分回灌持锁的计划本轮跳过，不与之争用
	rows, err := tx.Query(ctx,
		`SELECT rp.id FROM review_plans rp
		 JOIN mistakes m ON m.id = rp.mistake_id AND m.deleted_at IS NULL AND m.archived_at IS NULL
		 WHERE rp.user_id = $1 AND rp.next_review_at < $2
		 ORDER BY rp.next_review_at, rp.id LIMIT $3
		 FOR UPDATE OF rp SKIP LOCKED`, uid, missedBefore, cfg.DailyCap*cfg.WindowDays)
	if err != nil {
		return nil, err
	}
	var missed []missedPlan
	for rows.Next() {
		var p missedPlan
		if err := rows.Scan(&p.ID); err != nil {
			rows.Close()
			return nil, err
		}
		missed = append(missed, p)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, err
	}
	if len(missed) == 0 {
		return nil, nil
	}

	load, err := dayLoad(ctx, tx, uid, now, missedBefore, cfg.WindowDays)
	if err != nil {
		return nil, err
	}
	moves := planCatchUp(now, missed, load, cfg.DailyCap)
	for _, m := range moves {
		// next_review_at 守卫：行锁已持有，这里仅防御性确保不改动已被他处推进的计划
		if _, err := tx.Exec(ctx,
			`UPDATE review_plans SET next_review_at = $2 WHERE id = $1 AND next_review_at < $3`,
			m.PlanID, m.At, missedBefore); err != nil {
			return nil, err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, err
	}
	return moves, nil
}

// dayLoad 统计非漏复习计划在窗口各天的负载（今天含所有已到期但未超 Grace 的计划）。
func dayLoad(ctx context.Context, tx pgx.Tx, uid uuid.UUID, now, missedBefore time.Time, windowDays int) ([]int, error) {
	dayStart := now.UTC().Truncate(24 * time.Hour)
	end := dayStart.Add(time.Duration(windowDays) * 24 * time.Hour)
	rows, err := tx.Query(ctx,
		`SELECT GREATEST(0, floor(extract(epoch FROM (rp.next_review_at - $3::timestamptz)) / 86400))::int AS d, count(*)::int
		 FROM review_plans rp
		 JOIN mistakes m ON m.id = rp.mistake_id AND m.deleted_at IS NULL AND m.archived_at IS NULL
		 WHERE rp.user_id = $1 AND rp.next_review_at >= $2 AND rp.next_review_at < $4
		 GROUP BY 1`, uid, missedBefore, dayStart, end)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	load := make([]int, windowDays)
	for rows.Next() {
		var d, n int
		if err := rows.Scan(&d, &n); err != nil {
			return nil, err
		}
		if d >= 0 && d < windowDays {
			load[d] += n
		}
	}
	return load, rows.Err()
}
