package consumer_test

// 冒烟测试：账号注销生命周期（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：注销（冷静期内）清延后队列、停止推送、保留偏好与令牌；恢复后保留偏好并恢复推送；
// 冷静期届满最终清除偏好 / 延后队列 / 令牌；事件幂等；sweeper 在事件丢失时对账。

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	notificationv1 "github.com/phantommatthew/mathematics/gen/notification/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/notification/internal/consumer"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
)

func TestAccountLifecycleSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "8"+uid.String()[:10]); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO push_tokens (user_id, device_id, platform, token) VALUES ($1, $2, 'ios', 'aaaaaaaa-ios-token')`,
		uid, uuid.New()); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		for _, q := range []string{
			`DELETE FROM notification_deferred WHERE user_id = $1`,
			`DELETE FROM notification_preferences WHERE user_id = $1`,
			`DELETE FROM push_tokens WHERE user_id = $1`,
			`DELETE FROM users WHERE id = $1`,
		} {
			pool.Exec(ctx, q, uid)
		}
	})

	mock := server.NewMockProvider()
	srv := server.NewNotificationServer(pool, mock)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	quiet := &notificationv1.QuietHours{Start: "22:00", End: "07:00", Timezone: "Asia/Shanghai"}
	if _, err := srv.UpdatePreferences(sctx, &notificationv1.UpdatePreferencesRequest{
		Categories: map[string]bool{"system": false}, QuietHours: quiet}); err != nil {
		t.Fatal(err)
	}
	sh, _ := time.LoadLocation("Asia/Shanghai")
	night := time.Date(2026, 3, 10, 23, 0, 0, 0, sh)
	now := night
	defer consumer.SetNow(func() time.Time { return now })()

	c := consumer.New(pool, mock)
	lc := consumer.NewLifecycle(pool, 15)
	count := func(table string) (n int) {
		t.Helper()
		if err := pool.QueryRow(ctx, `SELECT count(*) FROM `+table+` WHERE user_id = $1`, uid).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return
	}
	userEvent := func(topic string) eventbus.Event {
		e, err := eventbus.NewEvent(topic, map[string]string{"user_id": uid.String()})
		if err != nil {
			t.Fatal(err)
		}
		return e
	}
	assign := func() eventbus.Event {
		e, _ := eventbus.NewAssignmentEvent(eventbus.TopicAssignmentAssigned, eventbus.AssignmentNotice{
			AssignmentID: uuid.NewString(), ClassID: uuid.NewString(), Title: "作业", UserID: uid.String(),
			PracticeSetID: uuid.NewString(), ExpiresAt: now.Add(72 * time.Hour)})
		return e
	}

	// 免打扰内产生一条延后推送
	if err := c.HandleAssignmentAssigned(ctx, assign()); err != nil {
		t.Fatal(err)
	}
	if count("notification_deferred") != 1 {
		t.Fatal("expected 1 deferred")
	}

	// 注销：清延后队列，保留偏好与令牌；事件重复投递幂等
	pool.Exec(ctx, `UPDATE users SET deleted_at = $2 WHERE id = $1`, uid, now)
	del := userEvent(eventbus.TopicUserDeleted)
	for i := 0; i < 2; i++ {
		if err := lc.HandleUserDeleted(ctx, del); err != nil {
			t.Fatal(err)
		}
	}
	if count("notification_deferred") != 0 || count("notification_preferences") != 1 || count("push_tokens") != 1 {
		t.Fatal("cooling: deferred must be cleared, prefs/tokens kept")
	}
	// 冷静期内：任何推送（即使非免打扰时段）都被丢弃；SendPush 补偿通道同样
	now = time.Date(2026, 3, 11, 12, 0, 0, 0, sh)
	if err := c.HandleAssignmentAssigned(ctx, assign()); err != nil {
		t.Fatal(err)
	}
	gen, _ := eventbus.NewEvent(eventbus.TopicGenerationCompleted, map[string]any{"set_id": uuid.NewString(), "total_count": 1, "user_id": uid.String()})
	if err := c.HandleGenerationCompleted(ctx, gen); err != nil {
		t.Fatal(err)
	}
	if _, _, err := server.Dispatch(ctx, pool, mock, uid, "review", time.Time{}, "t", "b", nil, now); err != nil {
		t.Fatal(err)
	}
	if len(mock.Sent()) != 0 || count("notification_deferred") != 0 {
		t.Fatalf("deleted account must receive nothing: sent=%d", len(mock.Sent()))
	}

	// 恢复：偏好保留，推送恢复
	pool.Exec(ctx, `UPDATE users SET deleted_at = NULL WHERE id = $1`, uid)
	if err := lc.HandleUserRestored(ctx, userEvent(eventbus.TopicUserRestored)); err != nil {
		t.Fatal(err)
	}
	got, _ := srv.GetPreferences(sctx, &notificationv1.GetPreferencesRequest{})
	if got.Categories["system"] || got.QuietHours == nil {
		t.Fatalf("prefs must survive restore: %+v", got)
	}
	if err := c.HandleAssignmentAssigned(ctx, assign()); err != nil {
		t.Fatal(err)
	}
	if len(mock.Sent()) != 1 {
		t.Fatalf("push should resume after restore, sent=%d", len(mock.Sent()))
	}

	// 再次注销，事件丢失：sweeper 在冷静期内不清偏好 / 令牌；届满后最终清除
	pool.Exec(ctx, `UPDATE users SET deleted_at = $2 WHERE id = $1`, uid, now)
	night2 := time.Date(2026, 3, 11, 23, 0, 0, 0, sh)
	pool.Exec(ctx, `INSERT INTO notification_deferred (user_id, category, title, deliver_at) VALUES ($1,'assignment','x',$2)`, uid, night2)
	if err := lc.SweepOnce(ctx); err != nil {
		t.Fatal(err)
	}
	if count("notification_deferred") != 0 || count("notification_preferences") != 1 || count("push_tokens") != 1 {
		t.Fatal("sweeper in cooling: only deferred cleared")
	}
	now = now.Add(15 * 24 * time.Hour)
	if err := lc.SweepOnce(ctx); err != nil {
		t.Fatal(err)
	}
	if count("notification_preferences") != 0 || count("push_tokens") != 0 || count("notification_deferred") != 0 {
		t.Fatal("after cooling: everything purged")
	}
	// 清除后用户读取偏好回到默认
	got, _ = srv.GetPreferences(sctx, &notificationv1.GetPreferencesRequest{})
	if got.QuietHours != nil || !got.Categories["system"] {
		t.Fatalf("defaults expected after purge: %+v", got)
	}
}
