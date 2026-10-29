package server_test

// 冒烟测试：refresh token 轮换并发窗口（真实 Postgres，SMOKE_DATABASE_URL 启用）。
// 修复前：GetRefreshToken（查）→ RevokeRefreshToken（改）先查后改，并发下同 token
// 可换出两对令牌；修复后 ConsumeRefreshToken 原子置位，影响行数=1 是唯一成功凭证。

import (
	"context"
	"fmt"
	"sync"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/user/internal/server"
)

func TestRefreshRotationConcurrencySmoke(t *testing.T) {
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

	if _, err := srv.SendSmsCode(ctx, &userv1.SendSmsCodeRequest{Phone: phone}); err != nil {
		t.Fatalf("SendSmsCode: %v", err)
	}
	var code string
	if err := pool.QueryRow(ctx,
		`SELECT code FROM sms_codes WHERE phone = $1 ORDER BY created_at DESC LIMIT 1`, phone).Scan(&code); err != nil {
		t.Fatalf("read sms code: %v", err)
	}
	login, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: code, DeviceId: deviceID.String()})
	if err != nil {
		t.Fatalf("Login: %v", err)
	}

	// 同一 refresh token 并发刷新 N 次：恰好 1 次成功，其余全部 Unauthenticated
	const n = 8
	var wg sync.WaitGroup
	results := make(chan error, n)
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := srv.RefreshToken(ctx, &userv1.RefreshTokenRequest{RefreshToken: login.RefreshToken})
			results <- err
		}()
	}
	wg.Wait()
	close(results)

	succeeded, rejected := 0, 0
	for err := range results {
		switch {
		case err == nil:
			succeeded++
		case status.Code(err) == codes.Unauthenticated:
			rejected++
		default:
			t.Fatalf("并发刷新出现意外错误: %v", err)
		}
	}
	if succeeded != 1 || rejected != n-1 {
		t.Fatalf("并发轮换应恰好 1 成功 %d 拒绝，实际 成功=%d 拒绝=%d（并发窗口未关闭）", n-1, succeeded, rejected)
	}

	// 库内终态：该用户活跃 refresh token 恰好 1 个（并发窗口若泄漏会 >1）
	var active int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM refresh_tokens WHERE user_id = $1 AND revoked_at IS NULL`,
		uuid.MustParse(login.User.Id)).Scan(&active); err != nil {
		t.Fatalf("count active tokens: %v", err)
	}
	if active != 1 {
		t.Fatalf("并发轮换后活跃 refresh token 应恰好 1 个，实际 %d（窗口泄漏）", active)
	}
}
