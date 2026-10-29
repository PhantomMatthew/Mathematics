package consumer_test

// 失败路径冒烟（SMOKE_DATABASE_URL 启用）：Provider 全部失败时事件不得被
// processed_events 标记吞掉——回滚后重投必须真正重试推送。
// 钉死修复前 bug：旧实现先 commit 再返回错误，重投命中幂等标记直接成功，推送永丢。

import (
	"context"
	"errors"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/notification/internal/consumer"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
)

// failingProvider 模拟 Provider 故障：全部发送失败。
type failingProvider struct{}

func (failingProvider) Name() string { return "failing" }
func (failingProvider) Send(context.Context, server.PushMessage) error {
	return errors.New("provider down")
}

func TestConsumerFailureRedeliverSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "6"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO push_tokens (user_id, device_id, platform, token) VALUES ($1, $2, 'ios', $3)`,
		uid, uuid.New(), "cccccccc-ios-token"); err != nil {
		t.Fatalf("insert push token: %v", err)
	}

	e, err := eventbus.NewEvent(eventbus.TopicMistakeRecognized, map[string]string{
		"mistake_id": uuid.NewString(), "user_id": uid.String(),
	})
	if err != nil {
		t.Fatal(err)
	}

	// 1. Provider 全失败：handler 返回错误，processed_events 不得落标记
	failC := consumer.New(pool, failingProvider{})
	if err := failC.HandleMistakeRecognized(ctx, e); err == nil {
		t.Fatal("provider 全失败应返回错误（触发重投）")
	}
	var marked int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM processed_events WHERE event_id = $1 AND consumer = $2`,
		uuid.MustParse(e.ID), consumer.Name).Scan(&marked); err != nil {
		t.Fatal(err)
	}
	if marked != 0 {
		t.Fatal("失败事件的 processed_events 标记必须随事务回滚，否则重投被吞")
	}

	// 2. Provider 恢复后重投同一事件：真正重试推送，且只送一台
	mock := server.NewMockProvider()
	okC := consumer.New(pool, mock)
	if err := okC.HandleMistakeRecognized(ctx, e); err != nil {
		t.Fatalf("重投应成功: %v", err)
	}
	if got := len(mock.Sent()); got != 1 {
		t.Fatalf("重投后应推送 1 台设备, got %d", got)
	}
	// 3. 再重复一次（幂等）：不再重复推送
	if err := okC.HandleMistakeRecognized(ctx, e); err != nil {
		t.Fatal(err)
	}
	if got := len(mock.Sent()); got != 1 {
		t.Fatalf("重复事件不应重复推送, sent=%d", got)
	}
}
