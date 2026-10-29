// Package syncretention 实施同步历史保留窗口（SYNC_PROTOCOL.md §8.2）。
//
// 安全性：
//   - 清理边界（sync_retention.min_cursor）只取「早于保留期的水位检查点」的 head。检查点在同步屏障
//     独占锁下记录；拉取排空后 cursor 会推进到 head，所以保留期内拉取过的客户端 cursor ≥ 边界，
//     不会误报 410；只有保留期以上未同步的客户端才会收到 CURSOR_EXPIRED。
//   - 先在屏障下推进边界并提交，再分批物理删除 sync_seq ≤ 边界且超期的 tombstone：
//     任何时刻被删除的行都已在边界之内，崩溃中断也不会留下「已删未标记」的状态。
//   - processed_mutations（push 幂等）按 applied_at 超过保留期清理，不涉及业务数据。
package syncretention

import (
	"context"
	"fmt"
	"log"
	"os"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/pgjob"
	"github.com/phantommatthew/mathematics/pkg/syncguard"
)

const (
	DefaultRetentionDays = 90
	DefaultInterval      = 6 * time.Hour
	DefaultBatch         = 1000
	checkpointEvery      = time.Hour
)

// TombstonePurger 物理删除 sync_seq ≤ floor 且 deleted_at < cutoff 的 tombstone，返回删除行数。
// 每次最多处理 batch 行/表；返回 more=true 表示可能还有剩余。
type TombstonePurger func(ctx context.Context, pool *pgxpool.Pool, floor int64, cutoff time.Time, batch int) (deleted int64, more bool, err error)

type Config struct {
	Scope     string // sync_retention.scope
	Sequence  string // 该域 sync_seq 序列名
	Retention time.Duration
	Batch     int
	// Purge 为 nil 表示该域没有 tombstone（仅清理幂等表，不推进边界）。
	Purge TombstonePurger
	// LockKey pgjob 咨询锁 key（每个域唯一）。
	LockKey int64
}

type Result struct {
	MutationsDeleted   int64
	TombstonesDeleted  int64
	Floor              int64
	CheckpointRecorded bool
}

// RetentionFromEnv 读取 SYNC_RETENTION_DAYS（默认 90；非法/≤0 回退默认）。
func RetentionFromEnv() time.Duration {
	days := DefaultRetentionDays
	if v := os.Getenv("SYNC_RETENTION_DAYS"); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n > 0 {
			days = n
		}
	}
	return time.Duration(days) * 24 * time.Hour
}

// IntervalFromEnv 读取 SYNC_CLEANUP_INTERVAL（time.Duration 格式，默认 6h；非法/≤0 回退默认）。
func IntervalFromEnv() time.Duration {
	if v := os.Getenv("SYNC_CLEANUP_INTERVAL"); v != "" {
		if d, err := time.ParseDuration(v); err == nil && d > 0 {
			return d
		}
	}
	return DefaultInterval
}

// EnabledFromEnv SYNC_CLEANUP_ENABLED（默认开；仅 false/0 关闭）。
func EnabledFromEnv() bool {
	switch os.Getenv("SYNC_CLEANUP_ENABLED") {
	case "false", "0", "FALSE", "False":
		return false
	}
	return true
}

// Start 后台周期执行（多实例只有拿到咨询锁者执行）。
func Start(ctx context.Context, pool *pgxpool.Pool, cfg Config, interval time.Duration) {
	log.Printf("同步历史清理已启用 scope=%s retention=%s interval=%s", cfg.Scope, cfg.Retention, interval)
	go pgjob.Loop(ctx, "sync-retention["+cfg.Scope+"]", pool, cfg.LockKey, interval, func(ctx context.Context) error {
		res, err := RunOnce(ctx, pool, cfg, time.Now())
		if err != nil {
			return err
		}
		if res.MutationsDeleted > 0 || res.TombstonesDeleted > 0 {
			log.Printf("同步历史清理 scope=%s 幂等记录=%d tombstone=%d 边界=%d",
				cfg.Scope, res.MutationsDeleted, res.TombstonesDeleted, res.Floor)
		}
		return nil
	})
}

// RunOnce 执行一轮清理；可重入、幂等。
func RunOnce(ctx context.Context, pool *pgxpool.Pool, cfg Config, now time.Time) (Result, error) {
	var res Result
	if cfg.Retention <= 0 {
		return res, fmt.Errorf("syncretention: retention must be positive")
	}
	if cfg.Batch <= 0 {
		cfg.Batch = DefaultBatch
	}
	cutoff := now.Add(-cfg.Retention)

	recorded, err := recordCheckpoint(ctx, pool, cfg, now)
	if err != nil {
		return res, err
	}
	res.CheckpointRecorded = recorded

	if res.MutationsDeleted, err = purgeMutations(ctx, pool, cutoff, cfg.Batch); err != nil {
		return res, err
	}
	if cfg.Purge == nil {
		return res, nil
	}

	if res.Floor, err = advanceFloor(ctx, pool, cfg, cutoff); err != nil {
		return res, err
	}
	if res.Floor == 0 {
		return res, nil
	}
	for {
		n, more, err := cfg.Purge(ctx, pool, res.Floor, cutoff, cfg.Batch)
		res.TombstonesDeleted += n
		if err != nil {
			return res, err
		}
		if !more || ctx.Err() != nil {
			return res, ctx.Err()
		}
	}
}

// recordCheckpoint 在屏障独占锁下记录当前 head；距上一检查点不足 checkpointEvery 则跳过。
func recordCheckpoint(ctx context.Context, pool *pgxpool.Pool, cfg Config, now time.Time) (bool, error) {
	if cfg.Purge == nil {
		return false, nil
	}
	tx, err := pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.ReadCommitted})
	if err != nil {
		return false, err
	}
	defer tx.Rollback(ctx)
	if err := syncguard.LockExclusive(ctx, tx, cfg.Sequence); err != nil {
		return false, fmt.Errorf("sync barrier: %w", err)
	}
	var recent bool
	if err := tx.QueryRow(ctx,
		`SELECT EXISTS (SELECT 1 FROM sync_retention_checkpoints WHERE scope = $1 AND recorded_at > $2)`,
		cfg.Scope, now.Add(-checkpointEvery)).Scan(&recent); err != nil {
		return false, err
	}
	if recent {
		return false, nil
	}
	head, err := syncguard.Head(ctx, tx, cfg.Sequence)
	if err != nil {
		return false, err
	}
	if _, err := tx.Exec(ctx,
		`INSERT INTO sync_retention_checkpoints(scope, head_seq, recorded_at) VALUES ($1, $2, $3)`,
		cfg.Scope, head, now); err != nil {
		return false, err
	}
	return true, tx.Commit(ctx)
}

func purgeMutations(ctx context.Context, pool *pgxpool.Pool, cutoff time.Time, batch int) (int64, error) {
	var total int64
	for {
		tag, err := pool.Exec(ctx,
			`DELETE FROM processed_mutations WHERE ctid IN
			   (SELECT ctid FROM processed_mutations WHERE applied_at < $1 LIMIT $2)`, cutoff, batch)
		if err != nil {
			return total, err
		}
		total += tag.RowsAffected()
		if tag.RowsAffected() < int64(batch) {
			return total, nil
		}
	}
}

// advanceFloor 在屏障独占锁下把边界推进到「最新的、早于 cutoff 的检查点」head（单调不回退）并
// 删除更早的检查点；返回当前生效边界（无可用检查点时返回既有边界，用于补完上次中断的物理清理）。
func advanceFloor(ctx context.Context, pool *pgxpool.Pool, cfg Config, cutoff time.Time) (int64, error) {
	tx, err := pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.ReadCommitted})
	if err != nil {
		return 0, err
	}
	defer tx.Rollback(ctx)
	if err := syncguard.LockExclusive(ctx, tx, cfg.Sequence); err != nil {
		return 0, fmt.Errorf("sync barrier: %w", err)
	}
	var head int64
	var at time.Time
	err = tx.QueryRow(ctx,
		`SELECT head_seq, recorded_at FROM sync_retention_checkpoints
		 WHERE scope = $1 AND recorded_at <= $2 ORDER BY recorded_at DESC LIMIT 1`,
		cfg.Scope, cutoff).Scan(&head, &at)
	if err == nil {
		if _, err = tx.Exec(ctx,
			`UPDATE sync_retention SET min_cursor = GREATEST(min_cursor, $2) WHERE scope = $1`,
			cfg.Scope, head); err != nil {
			return 0, err
		}
		if _, err = tx.Exec(ctx,
			`DELETE FROM sync_retention_checkpoints WHERE scope = $1 AND recorded_at < $2`,
			cfg.Scope, at); err != nil {
			return 0, err
		}
	} else if err != pgx.ErrNoRows {
		return 0, err
	}
	var floor int64
	if err := tx.QueryRow(ctx, `SELECT min_cursor FROM sync_retention WHERE scope = $1`, cfg.Scope).Scan(&floor); err != nil {
		return 0, err
	}
	return floor, tx.Commit(ctx)
}
