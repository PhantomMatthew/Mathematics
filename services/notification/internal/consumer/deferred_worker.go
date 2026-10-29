// 免打扰延后推送 worker：轮询 notification_deferred，到点认领后重新走偏好检查再投递。
// 认领即删除（at-most-once，与复习提醒 worker 一致）；到点时偏好可能已变化（类别被关、
// 免打扰时段被改），因此投递前必须重新决策：仍在免打扰则再次延后，已过期 / 类别关闭则丢弃。
package consumer

import (
	"context"
	"encoding/json"
	"log"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/services/notification/internal/policy"
	"github.com/phantommatthew/mathematics/services/notification/internal/repo/sqlcdb"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
)

// DeferredWorker 延后推送轮询 worker。
type DeferredWorker struct {
	pool     *pgxpool.Pool
	provider server.Provider
	interval time.Duration
	batch    int32
}

// NewDeferredWorker 默认每 30s 轮询、每批最多认领 100 条。
func NewDeferredWorker(pool *pgxpool.Pool, provider server.Provider, interval time.Duration) *DeferredWorker {
	if provider == nil {
		provider = server.NewMockProvider()
	}
	if interval <= 0 {
		interval = 30 * time.Second
	}
	return &DeferredWorker{pool: pool, provider: provider, interval: interval, batch: 100}
}

// Run 阻塞轮询直到 ctx 取消。
func (w *DeferredWorker) Run(ctx context.Context) {
	ticker := time.NewTicker(w.interval)
	defer ticker.Stop()
	for {
		if err := w.Tick(ctx); err != nil && ctx.Err() == nil {
			log.Printf("notification deferred worker: tick 失败: %v", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

// Tick 单轮：认领到期记录 → 过期丢弃 / 重新决策 → 投递。
func (w *DeferredWorker) Tick(ctx context.Context) error {
	now := nowFn()
	rows, err := sqlcdb.New(w.pool).ClaimDueDeferredNotifications(ctx,
		sqlcdb.ClaimDueDeferredNotificationsParams{DeliverAt: now, Limit: w.batch})
	if err != nil {
		return err
	}
	for _, r := range rows {
		var expires time.Time
		if r.ExpiresAt.Valid {
			expires = r.ExpiresAt.Time
		}
		if !expires.IsZero() && !now.Before(expires) {
			log.Printf("notification dropped: user=%s category=%s reason=expired_while_deferred title=%q", r.UserID, r.Category, r.Title)
			continue
		}
		data := map[string]string{}
		if err := json.Unmarshal(r.Data, &data); err != nil {
			log.Printf("notification deferred worker: data 无法解析（丢弃） id=%s: %v", r.ID, err)
			continue
		}
		_, failed, err := server.Dispatch(ctx, w.pool, w.provider, r.UserID, policy.Category(r.Category), expires, r.Title, r.Body, data, now)
		if err != nil {
			// 已认领：DB 故障时放回队列稍后重试，避免静默丢失
			log.Printf("notification deferred worker: 投递失败，1 分钟后重试 id=%s: %v", r.ID, err)
			if qerr := policy.Enqueue(ctx, w.pool, r.UserID, policy.Category(r.Category), r.Title, r.Body, data, now.Add(time.Minute), expires); qerr != nil {
				log.Printf("notification deferred worker: 放回队列失败（丢弃） id=%s: %v", r.ID, qerr)
			}
			continue
		}
		if failed > 0 {
			log.Printf("notification deferred worker: 部分设备投递失败 id=%s failed=%d", r.ID, failed)
		}
	}
	return nil
}
