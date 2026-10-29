package server_test

// 冒烟测试：短信验证码消费并发窗口（真实 Postgres，SMOKE_DATABASE_URL 启用）。
// 修复前：LatestSmsCode（查）→ ConsumeSmsCode（改）先查后改，并发下同一验证码
// 可换出两对令牌；修复后 ConsumeSmsCode 原子置位（WHERE consumed_at IS NULL），
// 影响行数=1 是登录继续的唯一凭证，落败方得 CODE_CONSUMED。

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

func TestSmsCodeConsumeConcurrencySmoke(t *testing.T) {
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
	if _, err := srv.SendSmsCode(ctx, &userv1.SendSmsCodeRequest{Phone: phone}); err != nil {
		t.Fatalf("SendSmsCode: %v", err)
	}
	var code string
	if err := pool.QueryRow(ctx,
		`SELECT code FROM sms_codes WHERE phone = $1 ORDER BY created_at DESC LIMIT 1`, phone).Scan(&code); err != nil {
		t.Fatalf("read sms code: %v", err)
	}

	// 同一验证码并发登录 N 次：恰好 1 次成功，其余全部 CODE_CONSUMED
	const n = 8
	var wg sync.WaitGroup
	results := make(chan error, n)
	for i := 0; i < n; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := srv.Login(ctx, &userv1.LoginRequest{Phone: phone, Code: code})
			results <- err
		}()
	}
	wg.Wait()
	close(results)

	succeeded, consumed := 0, 0
	for err := range results {
		switch {
		case err == nil:
			succeeded++
		case status.Code(err) == codes.FailedPrecondition:
			consumed++
		default:
			t.Fatalf("并发登录出现意外错误: %v", err)
		}
	}
	if succeeded != 1 || consumed != n-1 {
		t.Fatalf("并发登录应恰好 1 成功 %d 拒绝，实际 成功=%d 拒绝=%d（验证码并发窗口未关闭）",
			n-1, succeeded, consumed)
	}

	// 库内终态：该号码只创建了 1 个用户（窗口若泄漏会 >1）
	var users int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM users WHERE phone = $1`, phone).Scan(&users); err != nil {
		t.Fatalf("count users: %v", err)
	}
	if users != 1 {
		t.Fatalf("并发登录后该号码用户应恰好 1 个，实际 %d（一码多登）", users)
	}
}
