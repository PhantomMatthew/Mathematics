// Package syncguard prevents pulls from skipping sequence values allocated by
// transactions that have not committed yet.
package syncguard

import (
	"context"
	"fmt"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

func BeginPull(ctx context.Context, pool *pgxpool.Pool, sequence, scope string) (pgx.Tx, int64, error) {
	tx, err := pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.ReadCommitted})
	if err != nil {
		return nil, 0, err
	}
	if _, err = tx.Exec(ctx, `SELECT pg_advisory_xact_lock(1296127048, $1::regclass::oid::integer)`, sequence); err != nil {
		tx.Rollback(ctx)
		return nil, 0, fmt.Errorf("sync barrier: %w", err)
	}
	var floor int64
	if err = tx.QueryRow(ctx, `SELECT min_cursor FROM sync_retention WHERE scope = $1`, scope).Scan(&floor); err != nil {
		tx.Rollback(ctx)
		return nil, 0, fmt.Errorf("sync retention: %w", err)
	}
	return tx, floor, nil
}

// LockExclusive 取同步屏障独占锁（与 BeginPull 同一把）：持有期间无未提交的 seq 分配，
// 供保留水位检查点在一致快照下读取 head。
func LockExclusive(ctx context.Context, tx pgx.Tx, sequence string) error {
	_, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(1296127048, $1::regclass::oid::integer)`, sequence)
	return err
}

// Head 返回序列已分配的最大值（未分配过为 0）。须在 BeginPull/LockExclusive 事务内调用，
// 此时 ≤ head 的行均已提交；拉取排空后把 cursor 推进到 head，空闲但已同步的客户端
// 才不会因保留边界前移而被误判过期。
func Head(ctx context.Context, tx pgx.Tx, sequence string) (int64, error) {
	var head int64
	err := tx.QueryRow(ctx, `SELECT coalesce(pg_sequence_last_value($1::regclass), 0)`, sequence).Scan(&head)
	return head, err
}
