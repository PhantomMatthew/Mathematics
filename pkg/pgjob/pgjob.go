// Package pgjob runs periodic background jobs that must execute on at most one
// service instance at a time (Postgres session advisory lock as leader election).
package pgjob

import (
	"context"
	"log"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// RunLocked 执行 fn 一次；拿不到咨询锁（别的实例正在跑）则跳过，返回 ran=false。
func RunLocked(ctx context.Context, pool *pgxpool.Pool, key int64, fn func(context.Context) error) (ran bool, err error) {
	conn, err := pool.Acquire(ctx)
	if err != nil {
		return false, err
	}
	defer conn.Release()
	var got bool
	if err = conn.QueryRow(ctx, `SELECT pg_try_advisory_lock($1)`, key).Scan(&got); err != nil || !got {
		return false, err
	}
	defer func() {
		// ctx 取消后仍须解锁，否则连接回池后锁残留
		if _, uerr := conn.Exec(context.WithoutCancel(ctx), `SELECT pg_advisory_unlock($1)`, key); uerr != nil {
			log.Printf("pgjob: unlock %d: %v", key, uerr)
		}
	}()
	return true, fn(ctx)
}

// Loop 启动即执行一次，其后每 interval 执行一次，直到 ctx 取消；错误仅记日志。
func Loop(ctx context.Context, name string, pool *pgxpool.Pool, key int64, interval time.Duration, fn func(context.Context) error) {
	t := time.NewTicker(interval)
	defer t.Stop()
	for {
		if _, err := RunLocked(ctx, pool, key, fn); err != nil && ctx.Err() == nil {
			log.Printf("%s: 执行失败: %v", name, err)
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}
