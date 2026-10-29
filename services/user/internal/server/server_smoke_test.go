package server_test

// 冒烟测试：真实 Postgres 上的登录全流程（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：发码 → 重发拦截 → 读库取码 → 错码递增 attempts → 登录（upsert 用户 + 令牌对）
// → GetMe/UpdateMe → 刷新轮换（旧 jti 失效）→ Logout 后 refresh 失效。

import (
	"context"
	"fmt"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/user/internal/server"
)

func TestUserLoginFlowSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	authMgr := auth.NewManager("smoke-secret", "mistake-app")
	srv := server.NewUserServer(pool, authMgr, nil)

	phone := fmt.Sprintf("138%08d", uuid.New().ID()%100000000) // 11 位数字手机号，避免跨测试污染
	deviceID := uuid.New()

	// 1. 非法手机号
	if _, err := srv.SendSmsCode(ctx, &userv1.SendSmsCodeRequest{Phone: "123"}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("非法手机号应 InvalidArgument, got %v", err)
	}

	// 2. 发码
	sms, err := srv.SendSmsCode(ctx, &userv1.SendSmsCodeRequest{Phone: phone})
	if err != nil {
		t.Fatalf("SendSmsCode: %v", err)
	}
	if sms.TtlS != 300 || sms.ResendAfterS != 60 {
		t.Fatalf("sms ttl/resend 错误: %+v", sms)
	}

	// 3. 60s 内重发应被拦截
	if _, err := srv.SendSmsCode(ctx, &userv1.SendSmsCodeRequest{Phone: phone}); status.Code(err) != codes.ResourceExhausted {
		t.Fatalf("重发应 ResourceExhausted, got %v", err)
	}

	// 4. 从库里取出验证码
	var code string
	if err := pool.QueryRow(ctx,
		`SELECT code FROM sms_codes WHERE phone = $1 ORDER BY created_at DESC LIMIT 1`, phone).Scan(&code); err != nil {
		t.Fatalf("read sms code: %v", err)
	}

	// 5. 错码登录：Unauthenticated 且 attempts+1
	wrong := "000000"
	if wrong == code {
		wrong = "111111"
	}
	if _, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: wrong, DeviceId: deviceID.String()}); status.Code(err) != codes.Unauthenticated {
		t.Fatalf("错码登录应 Unauthenticated, got %v", err)
	}
	var attempts int
	if err := pool.QueryRow(ctx,
		`SELECT attempts FROM sms_codes WHERE phone = $1 ORDER BY created_at DESC LIMIT 1`, phone).Scan(&attempts); err != nil {
		t.Fatal(err)
	}
	if attempts != 1 {
		t.Fatalf("错码后 attempts = %d, want 1", attempts)
	}

	// 6. 正确验证码登录：签发令牌对 + 用户 upsert + 手机号脱敏
	login, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: code, DeviceId: deviceID.String()})
	if err != nil {
		t.Fatalf("Login: %v", err)
	}
	if login.AccessToken == "" || login.RefreshToken == "" {
		t.Fatal("令牌对不能为空")
	}
	if login.User.Phone != phone[:3]+"****"+phone[7:] {
		t.Fatalf("手机号未脱敏: %s", login.User.Phone)
	}
	uid := uuid.MustParse(login.User.Id)

	// 7. 验证码已消费：再次登录应失败
	if _, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: code, DeviceId: deviceID.String()}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("已消费验证码应 FailedPrecondition, got %v", err)
	}

	// 8. GetMe（access token 身份）
	accessClaims, err := authMgr.Parse(login.AccessToken, auth.TokenAccess)
	if err != nil {
		t.Fatalf("parse access token: %v", err)
	}
	actx := auth.ContextWithClaims(ctx, accessClaims)
	me, err := srv.GetMe(actx, &userv1.GetMeRequest{})
	if err != nil {
		t.Fatalf("GetMe: %v", err)
	}
	if me.Id != uid.String() {
		t.Fatalf("GetMe id = %s, want %s", me.Id, uid)
	}

	// 9. UpdateMe
	nickname, avatar := "小明", "https://example.com/a.png"
	var grade int32 = 7
	// 遗留 avatar_url 自由字符串不再接受新写入
	if _, err := srv.UpdateMe(actx, &userv1.UpdateMeRequest{AvatarUrl: &avatar}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("avatar_url 写入应 InvalidArgument, got %v", err)
	}
	me, err = srv.UpdateMe(actx, &userv1.UpdateMeRequest{Nickname: &nickname, Grade: &grade})
	if err != nil {
		t.Fatalf("UpdateMe: %v", err)
	}
	if me.Nickname != "小明" || me.Grade != 7 {
		t.Fatalf("UpdateMe 结果错误: %+v", me)
	}
	if _, err := srv.UpdateMe(actx, &userv1.UpdateMeRequest{Grade: func() *int32 { g := int32(13); return &g }()}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("grade=13 应 InvalidArgument, got %v", err)
	}

	// 10. 刷新轮换：旧 refresh 换新令牌对
	rotated, err := srv.RefreshToken(ctx, &userv1.RefreshTokenRequest{RefreshToken: login.RefreshToken})
	if err != nil {
		t.Fatalf("RefreshToken: %v", err)
	}
	if rotated.RefreshToken == login.RefreshToken {
		t.Fatal("轮换后 refresh token 应更换")
	}

	// 11. 旧 refresh 已吊销：复用应失败
	if _, err := srv.RefreshToken(ctx, &userv1.RefreshTokenRequest{RefreshToken: login.RefreshToken}); status.Code(err) != codes.Unauthenticated {
		t.Fatalf("旧 refresh 复用应 Unauthenticated, got %v", err)
	}

	// 12. Logout：吊销当前设备 refresh token
	if _, err := srv.Logout(actx, &userv1.LogoutRequest{}); err != nil {
		t.Fatalf("Logout: %v", err)
	}
	if _, err := srv.RefreshToken(ctx, &userv1.RefreshTokenRequest{RefreshToken: rotated.RefreshToken}); status.Code(err) != codes.Unauthenticated {
		t.Fatalf("Logout 后 refresh 应失效, got %v", err)
	}
}
