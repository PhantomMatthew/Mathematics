package server_test

// 冒烟测试：真实 Postgres 上的推送令牌闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：注册（upsert 幂等）→ 发送计数 → 注销 → 平台枚举校验。

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	notificationv1 "github.com/phantommatthew/mathematics/gen/notification/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
)

func TestNotificationSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "3"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}

	mock := server.NewMockProvider()
	srv := server.NewNotificationServer(pool, mock)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// 1. 注册两台设备（ios + android）
	iosDev, androidDev := uuid.New().String(), uuid.New().String()
	for _, reg := range [][3]string{
		{iosDev, "ios", "aaaaaaaa-ios-token"},
		{androidDev, "android", "bbbbbbbb-android-token"},
	} {
		if _, err := srv.RegisterPushToken(sctx, &notificationv1.RegisterPushTokenRequest{
			DeviceId: reg[0], Platform: reg[1], Token: reg[2],
		}); err != nil {
			t.Fatalf("RegisterPushToken %s: %v", reg[1], err)
		}
	}
	// upsert 幂等：同设备重复注册换 token，不新增记录
	if _, err := srv.RegisterPushToken(sctx, &notificationv1.RegisterPushTokenRequest{
		DeviceId: iosDev, Platform: "ios", Token: "cccccccc-ios-token-v2",
	}); err != nil {
		t.Fatalf("re-register: %v", err)
	}
	var n int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM push_tokens WHERE user_id = $1`, uid).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 2 {
		t.Fatalf("upsert 后应只有 2 台设备, got %d", n)
	}
	// Flutter iOS 从 APNs 切到 FCM 时，同一事务清除旧通道，不能重复投递。
	if _, err := srv.RegisterPushToken(sctx, &notificationv1.RegisterPushTokenRequest{
		DeviceId: iosDev, Platform: "fcm_ios", Token: "dddddddd-fcm-token",
	}); err != nil {
		t.Fatalf("register Flutter iOS: %v", err)
	}
	var legacyCount int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM push_tokens WHERE device_id = $1 AND platform = 'ios'`, iosDev).Scan(&legacyCount); err != nil {
		t.Fatal(err)
	}
	if legacyCount != 0 {
		t.Fatalf("旧 APNs 令牌应删除, got %d", legacyCount)
	}
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM push_tokens WHERE user_id = $1`, uid).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 2 {
		t.Fatalf("通道切换后仍应只有 2 台设备, got %d", n)
	}

	// 非法平台被拒
	_, err = srv.RegisterPushToken(sctx, &notificationv1.RegisterPushTokenRequest{
		DeviceId: uuid.New().String(), Platform: "harmonyos", Token: "x",
	})
	if status.Code(err) != codes.InvalidArgument {
		t.Fatalf("非法平台应 InvalidArgument, got %v", err)
	}

	// 2. SendPush：2 台设备全部送达
	push, err := srv.SendPush(sctx, &notificationv1.SendPushRequest{
		UserId: uid.String(), Title: "练习卷已备好", Body: "body",
		Data: map[string]string{"route": "/practice/set/1"},
	})
	if err != nil {
		t.Fatalf("SendPush: %v", err)
	}
	if push.Delivered != 2 || push.Failed != 0 {
		t.Fatalf("delivered/failed = %d/%d, want 2/0", push.Delivered, push.Failed)
	}
	sent := mock.Sent()
	if len(sent) != 2 {
		t.Fatalf("provider 应记录 2 条发送, got %d", len(sent))
	}
	// 通道切换后只应使用新的 FCM token，不再出现旧 APNs 投递。
	for _, msg := range sent {
		if msg.Platform == "fcm_ios" && msg.Token != "dddddddd-fcm-token" {
			t.Fatalf("FCM token 未被替换更新: %s", msg.Token)
		}
		if msg.Platform == "ios" {
			t.Fatalf("旧 APNs 通道不应继续投递: %+v", msg)
		}
		if msg.Title != "练习卷已备好" {
			t.Fatalf("title 透传错误: %q", msg.Title)
		}
	}

	// 3. 注销 android → 再发只剩 1 台
	if _, err := srv.UnregisterPushToken(sctx, &notificationv1.UnregisterPushTokenRequest{
		DeviceId: androidDev, Platform: "android",
	}); err != nil {
		t.Fatalf("UnregisterPushToken: %v", err)
	}
	// 重复注销 → NotFound
	_, err = srv.UnregisterPushToken(sctx, &notificationv1.UnregisterPushTokenRequest{
		DeviceId: androidDev, Platform: "android",
	})
	if status.Code(err) != codes.NotFound {
		t.Fatalf("重复注销应 NotFound, got %v", err)
	}
	push, err = srv.SendPush(sctx, &notificationv1.SendPushRequest{
		UserId: uid.String(), Title: "识别完成",
	})
	if err != nil {
		t.Fatalf("SendPush after unregister: %v", err)
	}
	if push.Delivered != 1 {
		t.Fatalf("注销后 delivered = %d, want 1", push.Delivered)
	}

	// 4. 用户隔离：别人的设备注销不动我的
	other := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, other, "4"+other.String()[:10]); err != nil {
		t.Fatal(err)
	}
	otherCtx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: other})
	_, err = srv.UnregisterPushToken(otherCtx, &notificationv1.UnregisterPushTokenRequest{
		DeviceId: iosDev, Platform: "fcm_ios",
	})
	if status.Code(err) != codes.NotFound {
		t.Fatalf("跨用户注销应 NotFound, got %v", err)
	}
	// 换账号重新注册同一设备时，旧账号不得残留可投递令牌。
	if _, err := srv.RegisterPushToken(otherCtx, &notificationv1.RegisterPushTokenRequest{
		DeviceId: iosDev, Platform: "fcm_ios", Token: "eeeeeeee-new-account-token",
	}); err != nil {
		t.Fatalf("register after account switch: %v", err)
	}
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM push_tokens WHERE user_id = $1`, uid).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 0 {
		t.Fatalf("旧账号仍残留 %d 个令牌", n)
	}
}
