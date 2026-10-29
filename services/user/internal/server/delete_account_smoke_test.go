package server_test

// 冒烟测试：用户注销（DeleteAccount）闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：注销后 deleted_at 落库、该用户全部 refresh token 被吊销（刷新被拒）、
// 冷静期内登录返回 ACCOUNT_COOLING 且验证码不被消费（迁移 000015 起；
// 恢复/放号全流程见 cooling_restore_smoke_test.go）、GetMe 不可见、重复注销幂等。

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

// seedSmsCode 直接落一条可用验证码，绕过 SendSmsCode 的 60s 重发间隔。
func seedSmsCode(t *testing.T, pool *pgxpool.Pool, phone, code string) {
	t.Helper()
	if _, err := pool.Exec(context.Background(),
		`INSERT INTO sms_codes (phone, code, expires_at) VALUES ($1, $2, now() + interval '5 minutes')`,
		phone, code); err != nil {
		t.Fatalf("seed sms code: %v", err)
	}
}

func TestDeleteAccountSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	authMgr := auth.NewManager("smoke-secret", "mistake-app")
	srv := server.NewUserServer(pool, authMgr, nil)

	phone := fmt.Sprintf("137%08d", uuid.New().ID()%100000000)
	deviceID := uuid.New()

	// 1. 正常登录拿到令牌对
	seedSmsCode(t, pool, phone, "654321")
	login, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: "654321", DeviceId: deviceID.String()})
	if err != nil {
		t.Fatalf("Login: %v", err)
	}
	uid := uuid.MustParse(login.User.Id)
	claims, err := authMgr.Parse(login.AccessToken, auth.TokenAccess)
	if err != nil {
		t.Fatalf("parse access token: %v", err)
	}
	actx := auth.ContextWithClaims(ctx, claims)

	// 2. 注销：软删除 + 吊销全部 refresh token
	if _, err := srv.DeleteAccount(actx, &userv1.DeleteAccountRequest{}); err != nil {
		t.Fatalf("DeleteAccount: %v", err)
	}
	var deleted bool
	if err := pool.QueryRow(ctx,
		`SELECT deleted_at IS NOT NULL FROM users WHERE id = $1`, uid).Scan(&deleted); err != nil {
		t.Fatalf("reload user: %v", err)
	}
	if !deleted {
		t.Fatal("注销后 deleted_at 应已置位")
	}
	var liveTokens int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM refresh_tokens WHERE user_id = $1 AND revoked_at IS NULL`, uid).Scan(&liveTokens); err != nil {
		t.Fatalf("count live tokens: %v", err)
	}
	if liveTokens != 0 {
		t.Fatalf("注销后应无存活 refresh token, got %d", liveTokens)
	}

	// 3. 刷新被拒（token 已吊销）
	if _, err := srv.RefreshToken(ctx, &userv1.RefreshTokenRequest{RefreshToken: login.RefreshToken}); status.Code(err) != codes.Unauthenticated {
		t.Fatalf("注销后刷新应 Unauthenticated, got %v", err)
	}

	// 4. 冷静期内登录：FailedPrecondition + ACCOUNT_COOLING（可恢复信号），验证码不被消费
	seedSmsCode(t, pool, phone, "123456")
	_, err = srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: "123456", DeviceId: deviceID.String()})
	if status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("冷静期内登录应 FailedPrecondition, got %v", err)
	}
	if msg := status.Convert(err).Message(); !strings.HasPrefix(msg, "ACCOUNT_COOLING:") {
		t.Fatalf("冷静期内登录应返回 ACCOUNT_COOLING 前缀, got %q", msg)
	}
	var consumed bool
	if err := pool.QueryRow(ctx,
		`SELECT consumed_at IS NOT NULL FROM sms_codes WHERE phone = $1 ORDER BY created_at DESC LIMIT 1`,
		phone).Scan(&consumed); err != nil {
		t.Fatalf("check code consumed: %v", err)
	}
	if consumed {
		t.Fatal("冷静期信号不应消费验证码（用户确认后需用同一验证码重试）")
	}

	// 5. GetMe 对已注销用户不可见
	if _, err := srv.GetMe(actx, &userv1.GetMeRequest{}); status.Code(err) != codes.NotFound {
		t.Fatalf("注销后 GetMe 应 NotFound, got %v", err)
	}

	// 6. 重复注销幂等：仍返回成功
	if _, err := srv.DeleteAccount(actx, &userv1.DeleteAccountRequest{}); err != nil {
		t.Fatalf("重复注销应幂等成功: %v", err)
	}
}
