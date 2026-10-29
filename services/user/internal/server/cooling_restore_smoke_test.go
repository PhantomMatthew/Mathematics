package server_test

// 冒烟测试：手机号放号重注册 + 15 天注销冷静期（迁移 000015，SMOKE_DATABASE_URL 启用）。
// 覆盖：冷静期内登录得 ACCOUNT_COOLING 且验证码未消费 → confirm_restore 恢复成功
// （user_id 不变、资料完好）→ 恢复后再次登录正常；超期（deleted_at 为 16 天前）
// 自动注册新 user_id、老软删行原样保留；部分唯一索引 users_phone_active_key 语义。
//
// schema 探测：依赖部分唯一索引 users_phone_active_key（000015）；库未补迁时整体跳过。

import (
	"context"
	"fmt"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/user/internal/server"
)

// requirePhoneReleaseSchema 探测 000015 部分唯一索引，未迁移则跳过。
func requirePhoneReleaseSchema(t *testing.T, pool *pgxpool.Pool) {
	t.Helper()
	var exists bool
	if err := pool.QueryRow(context.Background(),
		`SELECT EXISTS (SELECT 1 FROM pg_indexes WHERE indexname = 'users_phone_active_key')`).Scan(&exists); err != nil {
		t.Fatalf("probe schema: %v", err)
	}
	if !exists {
		t.Skip("users_phone_active_key 不存在：迁移 000015 未应用，跳过放号/冷静期冒烟")
	}
}

func TestDeleteCoolingRestoreSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	requirePhoneReleaseSchema(t, pool)

	authMgr := auth.NewManager("smoke-secret", "mistake-app")
	srv := server.NewUserServer(pool, authMgr, nil)

	phone := fmt.Sprintf("136%08d", uuid.New().ID()%100000000)
	deviceID := uuid.New()

	// 1. 注册并写入资料（恢复后需完好）
	seedSmsCode(t, pool, phone, "111111")
	login, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: "111111", DeviceId: deviceID.String()})
	if err != nil {
		t.Fatalf("Login: %v", err)
	}
	uid := login.User.Id
	claims, err := authMgr.Parse(login.AccessToken, auth.TokenAccess)
	if err != nil {
		t.Fatalf("parse access token: %v", err)
	}
	actx := auth.ContextWithClaims(ctx, claims)
	nickname := "冷静期小明"
	if _, err := srv.UpdateMe(actx, &userv1.UpdateMeRequest{Nickname: &nickname}); err != nil {
		t.Fatalf("UpdateMe: %v", err)
	}

	// 2. 注销
	if _, err := srv.DeleteAccount(actx, &userv1.DeleteAccountRequest{}); err != nil {
		t.Fatalf("DeleteAccount: %v", err)
	}

	// 3. 冷静期内登录（未确认恢复）：ACCOUNT_COOLING + 剩余天数，验证码不消费
	seedSmsCode(t, pool, phone, "222222")
	_, err = srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: "222222", DeviceId: deviceID.String()})
	if status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("冷静期登录应 FailedPrecondition, got %v", err)
	}
	msg := status.Convert(err).Message()
	if !strings.HasPrefix(msg, "ACCOUNT_COOLING: ") || !strings.Contains(msg, "剩余") {
		t.Fatalf("ACCOUNT_COOLING 消息应含剩余天数, got %q", msg)
	}
	var consumed bool
	if err := pool.QueryRow(ctx,
		`SELECT consumed_at IS NOT NULL FROM sms_codes WHERE phone = $1 ORDER BY created_at DESC LIMIT 1`,
		phone).Scan(&consumed); err != nil {
		t.Fatalf("check code consumed: %v", err)
	}
	if consumed {
		t.Fatal("ACCOUNT_COOLING 不应消费验证码")
	}

	// 4. 同一验证码 confirm_restore=true 重试：恢复成功，user_id 不变、资料完好
	restored, err := srv.Login(ctx, &userv1.LoginRequest{
		Phone: phone, Code: "222222", DeviceId: deviceID.String(), ConfirmRestore: true,
	})
	if err != nil {
		t.Fatalf("confirm_restore 登录: %v", err)
	}
	if restored.User.Id != uid {
		t.Fatalf("恢复应保留原 user_id: got %s, want %s", restored.User.Id, uid)
	}
	if restored.User.Nickname != nickname {
		t.Fatalf("恢复后资料应完好: nickname = %q, want %q", restored.User.Nickname, nickname)
	}
	var deleted bool
	if err := pool.QueryRow(ctx,
		`SELECT deleted_at IS NOT NULL FROM users WHERE id = $1`, uid).Scan(&deleted); err != nil {
		t.Fatalf("reload user: %v", err)
	}
	if deleted {
		t.Fatal("恢复后 deleted_at 应已清除")
	}
	// 恢复成功即消费验证码：同码再试应 CODE_CONSUMED
	if _, err := srv.Login(ctx, &userv1.LoginRequest{
		Phone: phone, Code: "222222", DeviceId: deviceID.String(), ConfirmRestore: true,
	}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("恢复后验证码应已消费, got %v", err)
	}

	// 5. 恢复后再次登录（新验证码）正常
	seedSmsCode(t, pool, phone, "333333")
	again, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: "333333", DeviceId: deviceID.String()})
	if err != nil {
		t.Fatalf("恢复后再次登录: %v", err)
	}
	if again.User.Id != uid {
		t.Fatalf("恢复后登录应仍是原账号: got %s, want %s", again.User.Id, uid)
	}
}

func TestPhoneReleaseAfterCoolingSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	requirePhoneReleaseSchema(t, pool)

	authMgr := auth.NewManager("smoke-secret", "mistake-app")
	srv := server.NewUserServer(pool, authMgr, nil)

	phone := fmt.Sprintf("135%08d", uuid.New().ID()%100000000)

	// 1. 直接构造一条 16 天前注销的软删行（越过冷静期，缺省 15 天）
	var oldID string
	if err := pool.QueryRow(ctx,
		`INSERT INTO users (phone, nickname, deleted_at)
		 VALUES ($1, '老用户', now() - interval '16 days') RETURNING id`,
		phone).Scan(&oldID); err != nil {
		t.Fatalf("seed deleted user: %v", err)
	}

	// 2. 该号码登录：视为放号，自动注册全新账号
	seedSmsCode(t, pool, phone, "444444")
	login, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: "444444", DeviceId: uuid.New().String()})
	if err != nil {
		t.Fatalf("放号登录应自动注册: %v", err)
	}
	if login.User.Id == oldID {
		t.Fatal("放号重注册应是新 user_id")
	}

	// 3. 老软删行原样保留
	var oldDeleted bool
	var oldNickname string
	if err := pool.QueryRow(ctx,
		`SELECT deleted_at IS NOT NULL, nickname FROM users WHERE id = $1`, oldID).Scan(&oldDeleted, &oldNickname); err != nil {
		t.Fatalf("reload old row: %v", err)
	}
	if !oldDeleted || oldNickname != "老用户" {
		t.Fatalf("老软删行应原样保留: deleted=%v nickname=%q", oldDeleted, oldNickname)
	}

	// 4. 部分唯一索引：一删一活可共存（上面已证），两活跃行同号冲突
	if _, err := pool.Exec(ctx,
		`INSERT INTO users (phone) VALUES ($1)`, phone); err == nil {
		t.Fatal("两活跃行同号应被 users_phone_active_key 拒绝")
	}
	// 再插一条软删行同号：允许多行软删共存
	if _, err := pool.Exec(ctx,
		`INSERT INTO users (phone, deleted_at) VALUES ($1, now())`, phone); err != nil {
		t.Fatalf("多软删行同号应允许: %v", err)
	}
}
