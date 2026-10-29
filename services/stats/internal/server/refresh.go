package server

import (
	"context"
	"log"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/services/stats/internal/repo/sqlcdb"
)

// RefreshOnce 立即刷新一次 mv_kp_weakness（CONCURRENTLY，不阻塞读）。
// 供后台调度与测试使用。
func RefreshOnce(ctx context.Context, pool *pgxpool.Pool) error {
	return sqlcdb.New(pool).RefreshKpWeakness(ctx)
}

// RunRefresher 后台刷新循环：启动即刷新一次，之后每 interval 刷新。
// 失败只记日志不退出，下一轮重试。ctx 取消时返回。
func RunRefresher(ctx context.Context, pool *pgxpool.Pool, interval time.Duration) {
	if err := RefreshOnce(ctx, pool); err != nil {
		log.Printf("stats: refresh mv_kp_weakness: %v", err)
	}
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			if err := RefreshOnce(ctx, pool); err != nil {
				log.Printf("stats: refresh mv_kp_weakness: %v", err)
			}
		}
	}
}
