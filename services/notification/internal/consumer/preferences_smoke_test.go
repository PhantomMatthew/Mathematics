package consumer_test

// 冒烟测试：通知偏好与免打扰闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：偏好 RPC 严格校验与整体替换；类别关闭丢弃；免打扰期间作业延后 / 过期丢弃 / system 丢弃；
// 重复事件幂等不重复入延后队列；延后 worker 到点重新套用偏好后投递。

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	notificationv1 "github.com/phantommatthew/mathematics/gen/notification/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/notification/internal/consumer"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
)

func TestPreferencesSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "7"+uid.String()[:10]); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO push_tokens (user_id, device_id, platform, token) VALUES ($1, $2, 'ios', 'aaaaaaaa-ios-token')`,
		uid, uuid.New()); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		pool.Exec(ctx, `DELETE FROM notification_deferred WHERE user_id = $1`, uid)
		pool.Exec(ctx, `DELETE FROM notification_preferences WHERE user_id = $1`, uid)
		pool.Exec(ctx, `DELETE FROM push_tokens WHERE user_id = $1`, uid)
		pool.Exec(ctx, `DELETE FROM users WHERE id = $1`, uid)
	})

	mock := server.NewMockProvider()
	srv := server.NewNotificationServer(pool, mock)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// 默认：全开、无免打扰、updated_at 为空
	got, err := srv.GetPreferences(sctx, &notificationv1.GetPreferencesRequest{})
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Categories) != 3 || !got.Categories["review"] || !got.Categories["assignment"] || !got.Categories["system"] ||
		got.QuietHours != nil || got.UpdatedAt != nil {
		t.Fatalf("default prefs = %+v", got)
	}

	// 严格校验
	for name, req := range map[string]*notificationv1.UpdatePreferencesRequest{
		"INVALID_NOTIFICATION_CATEGORY": {Categories: map[string]bool{"promo": true}},
		"INVALID_QUIET_TIME":            {QuietHours: &notificationv1.QuietHours{Start: "25:00", End: "07:00", Timezone: "UTC"}},
		"INVALID_TIMEZONE":              {QuietHours: &notificationv1.QuietHours{Start: "22:00", End: "07:00", Timezone: "Nope/Zone"}},
		"INVALID_QUIET_HOURS":           {QuietHours: &notificationv1.QuietHours{Start: "07:00", End: "07:00", Timezone: "UTC"}},
	} {
		_, err := srv.UpdatePreferences(sctx, req)
		st, _ := status.FromError(err)
		if st.Code() != codes.InvalidArgument || len(st.Message()) < len(name) || st.Message()[:len(name)] != name {
			t.Errorf("%s: err = %v", name, err)
		}
	}
	if got, _ := srv.GetPreferences(sctx, &notificationv1.GetPreferencesRequest{}); got.UpdatedAt != nil {
		t.Fatal("invalid updates must not persist")
	}

	// 设置免打扰 22:00-07:00 上海；system 关闭 → 整体替换
	setPrefs := func(cats map[string]bool, q *notificationv1.QuietHours) {
		t.Helper()
		if _, err := srv.UpdatePreferences(sctx, &notificationv1.UpdatePreferencesRequest{Categories: cats, QuietHours: q}); err != nil {
			t.Fatalf("UpdatePreferences: %v", err)
		}
	}
	quiet := &notificationv1.QuietHours{Start: "22:00", End: "07:00", Timezone: "Asia/Shanghai"}
	setPrefs(map[string]bool{"system": false}, quiet)
	got, _ = srv.GetPreferences(sctx, &notificationv1.GetPreferencesRequest{})
	if got.Categories["system"] || !got.Categories["review"] || got.QuietHours.Timezone != "Asia/Shanghai" || got.UpdatedAt == nil {
		t.Fatalf("saved prefs = %+v", got)
	}

	sh, _ := time.LoadLocation("Asia/Shanghai")
	night := time.Date(2026, 3, 10, 23, 0, 0, 0, sh)
	defer consumer.SetNow(func() time.Time { return night })()
	c := consumer.New(pool, mock)

	countDeferred := func() (n int, at time.Time) {
		t.Helper()
		if err := pool.QueryRow(ctx,
			`SELECT count(*), COALESCE(max(deliver_at), 'epoch') FROM notification_deferred WHERE user_id = $1`, uid).Scan(&n, &at); err != nil {
			t.Fatal(err)
		}
		return
	}
	assignEvent := func(expires time.Time) eventbus.Event {
		t.Helper()
		e, err := eventbus.NewAssignmentEvent(eventbus.TopicAssignmentAssigned, eventbus.AssignmentNotice{
			AssignmentID: uuid.NewString(), ClassID: uuid.NewString(), ClassName: "初三(1)班", Title: "作业",
			UserID: uid.String(), PracticeSetID: uuid.NewString(), ExpiresAt: expires,
		})
		if err != nil {
			t.Fatal(err)
		}
		return e
	}

	// 1. 作业在免打扰内 → 延后到 07:00，不推送；重复事件不重复入队
	e1 := assignEvent(night.Add(72 * time.Hour))
	for i := 0; i < 2; i++ {
		if err := c.HandleAssignmentAssigned(ctx, e1); err != nil {
			t.Fatal(err)
		}
	}
	n, at := countDeferred()
	if n != 1 || !at.Equal(time.Date(2026, 3, 11, 7, 0, 0, 0, sh)) || len(mock.Sent()) != 0 {
		t.Fatalf("deferred n=%d at=%v sent=%d", n, at, len(mock.Sent()))
	}

	// 2. 延后后已过 expires_at → 丢弃；事件仍被标记已处理
	e2 := assignEvent(night.Add(2 * time.Hour))
	if err := c.HandleAssignmentAssigned(ctx, e2); err != nil {
		t.Fatal(err)
	}
	if n, _ := countDeferred(); n != 1 {
		t.Fatalf("expired event must not be deferred, n=%d", n)
	}
	var processed int
	pool.QueryRow(ctx, `SELECT count(*) FROM processed_events WHERE event_id = $1`, uuid.MustParse(e2.ID)).Scan(&processed)
	if processed != 1 {
		t.Fatal("dropped event must be marked processed")
	}

	// 3. system 类（generation.completed）在免打扰内 / 类别关闭 → 丢弃
	gen, _ := eventbus.NewEvent(eventbus.TopicGenerationCompleted, map[string]any{
		"set_id": uuid.NewString(), "total_count": 5, "user_id": uid.String()})
	if err := c.HandleGenerationCompleted(ctx, gen); err != nil {
		t.Fatal(err)
	}
	if len(mock.Sent()) != 0 {
		t.Fatal("system push must be dropped")
	}

	// 4. 到点：07:01 worker 投递延后的作业推送（再次套用偏好 → 已不在免打扰）
	morning := time.Date(2026, 3, 11, 7, 1, 0, 0, sh)
	consumer.SetNow(func() time.Time { return morning })
	w := consumer.NewDeferredWorker(pool, mock, time.Second)
	if err := w.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	if n, _ := countDeferred(); n != 0 || len(mock.Sent()) != 1 {
		t.Fatalf("after tick: deferred=%d sent=%d", n, len(mock.Sent()))
	}

	// 5. 延后期间用户关闭作业类别 → worker 到点丢弃
	consumer.SetNow(func() time.Time { return night })
	e3 := assignEvent(night.Add(72 * time.Hour))
	if err := c.HandleAssignmentAssigned(ctx, e3); err != nil {
		t.Fatal(err)
	}
	setPrefs(map[string]bool{"assignment": false}, quiet)
	consumer.SetNow(func() time.Time { return morning })
	if err := w.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	if n, _ := countDeferred(); n != 0 || len(mock.Sent()) != 1 {
		t.Fatalf("category off at delivery: deferred=%d sent=%d", n, len(mock.Sent()))
	}
}
