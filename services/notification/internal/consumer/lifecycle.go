package consumer

// 账号生命周期（与 org-svc 同一套路：users.deleted_at 是唯一事实源，事件只提供 user_id）：
//
//	user.deleted  → 冷静期内：清除延后队列，之后发送前一律丢弃（policy.AccountDeleted）；偏好与设备令牌保留以便恢复
//	user.restored → 冷静期内恢复：users.deleted_at 已清空，不删任何数据（偏好原样保留），推送自动恢复
//	冷静期届满    → 最终清除：删除偏好、延后队列与设备令牌（不可逆，仅事件 / sweeper 触发）
//
// 事件乱序 / 重复 / 过期都收敛到按 users 当前状态对账的同一结果；sweeper 兜底事件丢失。

import (
	"context"
	"errors"
	"log"
	"os"
	"strconv"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/notification/internal/repo/sqlcdb"
)

// DefaultCoolingDays 账号注销冷静期缺省值（与 user-svc USER_DELETE_COOLING_DAYS 一致）。
const DefaultCoolingDays = 15

// 事件去重标记的 event_id 命名空间：processed_events 主键仅 event_id，多服务共库（devstack）时
// 同一 user.deleted 事件会被 org-svc 先标记，直接用原 event_id 会让本服务被误判为重复。
var accountEventNS = uuid.MustParse("3b8f0a52-7c1e-4d64-9a0b-5e2f6c1d7a38")

// Lifecycle 账号注销 / 恢复 / 清除处理。
type Lifecycle struct {
	pool        *pgxpool.Pool
	coolingDays int
}

// NewLifecycle coolingDays<=0 表示无冷静期（注销即最终清除）。
func NewLifecycle(pool *pgxpool.Pool, coolingDays int) *Lifecycle {
	return &Lifecycle{pool: pool, coolingDays: coolingDays}
}

// CoolingDaysFromEnv 读 NOTIFICATION_USER_DELETE_COOLING_DAYS，其次 USER_DELETE_COOLING_DAYS，缺省 15
// （须与 user-svc 一致）。非法值返回错误，由启动方拒绝启动。
func CoolingDaysFromEnv() (int, error) {
	for _, k := range []string{"NOTIFICATION_USER_DELETE_COOLING_DAYS", "USER_DELETE_COOLING_DAYS"} {
		if v := os.Getenv(k); v != "" {
			n, err := strconv.Atoi(v)
			if err != nil {
				return 0, errors.New(k + "=" + v + " 非法（需整数天数）")
			}
			return n, nil
		}
	}
	return DefaultCoolingDays, nil
}

func (l *Lifecycle) coolingExpired(deletedAt, now time.Time) bool {
	if l.coolingDays <= 0 {
		return true
	}
	return !deletedAt.Add(time.Duration(l.coolingDays) * 24 * time.Hour).After(now)
}

// apply 按 users.deleted_at 对账单个用户（调用方负责事务）。
func (l *Lifecycle) apply(ctx context.Context, tx pgx.Tx, uid uuid.UUID, now time.Time) error {
	q := sqlcdb.New(tx)
	deletedAt, err := q.GetAccountDeletedAt(ctx, uid)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	switch {
	case !deletedAt.Valid:
		return nil // 已恢复（或从未注销）：保留偏好与令牌
	case l.coolingExpired(deletedAt.Time, now):
		d, _ := q.DeleteDeferredForUser(ctx, uid)
		p, err := q.DeletePreferencesForUser(ctx, uid)
		if err != nil {
			return err
		}
		t, err := q.DeletePushTokensForUser(ctx, uid)
		if err != nil {
			return err
		}
		log.Printf("notification lifecycle: purged user=%s deferred=%d preferences=%d push_tokens=%d", uid, d, p, t)
		return nil
	default:
		_, err = q.DeleteDeferredForUser(ctx, uid)
		return err
	}
}

// HandleUserDeleted 消费 user.deleted。
func (l *Lifecycle) HandleUserDeleted(ctx context.Context, e eventbus.Event) error {
	return l.handle(ctx, e)
}

// HandleUserRestored 消费 user.restored。
func (l *Lifecycle) HandleUserRestored(ctx context.Context, e eventbus.Event) error {
	return l.handle(ctx, e)
}

func (l *Lifecycle) handle(ctx context.Context, e eventbus.Event) error {
	var p struct {
		UserID string `json:"user_id"`
	}
	if err := e.DecodePayload(&p); err != nil {
		log.Printf("notification lifecycle: 无法解析的 payload（跳过） event=%s: %v", e.ID, err)
		return nil
	}
	uid, err := uuid.Parse(p.UserID)
	if err != nil {
		log.Printf("notification lifecycle: 非法 user_id（跳过） event=%s user_id=%q", e.ID, p.UserID)
		return nil
	}
	eid, err := uuid.Parse(e.ID)
	if err != nil {
		log.Printf("notification lifecycle: 非法 event_id（跳过） event=%q", e.ID)
		return nil
	}
	marker := uuid.NewSHA1(accountEventNS, []byte(Name+"|"+eid.String()))

	tx, err := l.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	tag, err := tx.Exec(ctx,
		`INSERT INTO processed_events (event_id, consumer) VALUES ($1, $2) ON CONFLICT (event_id) DO NOTHING`,
		marker, Name)
	if err != nil {
		return err
	}
	if tag.RowsAffected() == 0 {
		return nil // 重复事件
	}
	if err := l.apply(ctx, tx, uid, nowFn()); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// RunSweeper 兜底对账（无 Kafka / 事件丢失 / 冷静期自然届满）。
func (l *Lifecycle) RunSweeper(ctx context.Context, every time.Duration) {
	t := time.NewTicker(every)
	defer t.Stop()
	for {
		if err := l.SweepOnce(ctx); err != nil && ctx.Err() == nil {
			log.Printf("notification lifecycle sweeper: %v", err)
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

// SweepOnce 执行一轮对账。
func (l *Lifecycle) SweepOnce(ctx context.Context) error {
	now := nowFn()
	cutoff := now
	if l.coolingDays > 0 {
		cutoff = now.Add(-time.Duration(l.coolingDays) * 24 * time.Hour)
	}
	users, err := sqlcdb.New(l.pool).ListDeletedUsersNeedingNotificationCleanup(ctx, pgtype.Timestamptz{Time: cutoff, Valid: true})
	if err != nil {
		return err
	}
	for _, u := range users {
		if err := l.reconcile(ctx, u.ID, now); err != nil {
			log.Printf("notification lifecycle sweeper: reconcile %s: %v", u.ID, err)
		}
	}
	return nil
}

func (l *Lifecycle) reconcile(ctx context.Context, uid uuid.UUID, now time.Time) error {
	tx, err := l.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	if err := l.apply(ctx, tx, uid, now); err != nil {
		return err
	}
	return tx.Commit(ctx)
}
