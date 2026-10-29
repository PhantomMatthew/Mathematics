package consumer_test

// 冒烟测试：事件消费 handler 级闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：mistake.recognized / generation.completed 推送文案与发送次数、
// processed_events 幂等（重复事件不重复推送）、缺 user_id 返回错误重投。

import (
	"context"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/notification/internal/consumer"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
)

func smokeDSN(t *testing.T) string {
	t.Helper()
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	return dsn
}

func TestConsumerSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "5"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	// 两台设备令牌
	for _, tok := range []struct{ platform, token string }{
		{"ios", "aaaaaaaa-ios-token"}, {"android", "bbbbbbbb-android-token"},
	} {
		if _, err := pool.Exec(ctx,
			`INSERT INTO push_tokens (user_id, device_id, platform, token) VALUES ($1, $2, $3, $4)`,
			uid, uuid.New(), tok.platform, tok.token); err != nil {
			t.Fatalf("insert push token: %v", err)
		}
	}

	mock := server.NewMockProvider()
	c := consumer.New(pool, mock)

	// 1. mistake.recognized → 推送「错题识别完成，快去确认」
	mistakeID := uuid.New()
	e1, err := eventbus.NewEvent(eventbus.TopicMistakeRecognized, map[string]string{
		"mistake_id": mistakeID.String(), "user_id": uid.String(),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := c.HandleMistakeRecognized(ctx, e1); err != nil {
		t.Fatalf("HandleMistakeRecognized: %v", err)
	}
	sent := mock.Sent()
	if len(sent) != 2 {
		t.Fatalf("应推送 2 台设备, got %d", len(sent))
	}
	for _, msg := range sent {
		if msg.Body != "错题识别完成，快去确认" {
			t.Fatalf("body 文案错误: %q", msg.Body)
		}
		if msg.Data["route"] != "/mistakes/"+mistakeID.String() {
			t.Fatalf("跳转载荷错误: %v", msg.Data)
		}
	}

	// 2. 幂等：同一事件重投不再推送
	if err := c.HandleMistakeRecognized(ctx, e1); err != nil {
		t.Fatalf("重复事件应直接成功: %v", err)
	}
	if n := len(mock.Sent()); n != 2 {
		t.Fatalf("重复事件不应再推送, sent=%d", n)
	}

	// 3. generation.completed → 推送「你的举一反三练习卷已备好，共 3 题」
	setID := uuid.New()
	e2, err := eventbus.NewEvent(eventbus.TopicGenerationCompleted, map[string]any{
		"set_id": setID.String(), "total_count": 3, "user_id": uid.String(),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := c.HandleGenerationCompleted(ctx, e2); err != nil {
		t.Fatalf("HandleGenerationCompleted: %v", err)
	}
	sent = mock.Sent()
	if len(sent) != 4 {
		t.Fatalf("累计应推送 4 条, got %d", len(sent))
	}
	for _, msg := range sent[2:] {
		if msg.Body != "你的举一反三练习卷已备好，共 3 题" {
			t.Fatalf("body 文案错误: %q", msg.Body)
		}
		if msg.Data["route"] != "/practice/sets/"+setID.String() {
			t.Fatalf("跳转载荷错误: %v", msg.Data)
		}
	}
	// 幂等
	if err := c.HandleGenerationCompleted(ctx, e2); err != nil {
		t.Fatalf("重复事件应直接成功: %v", err)
	}
	if n := len(mock.Sent()); n != 4 {
		t.Fatalf("重复事件不应再推送, sent=%d", n)
	}

	// 4. 缺 user_id → 返回错误（重投，待生产方补字段）
	e3, err := eventbus.NewEvent(eventbus.TopicMistakeRecognized, map[string]string{
		"mistake_id": uuid.NewString(),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := c.HandleMistakeRecognized(ctx, e3); err == nil {
		t.Fatal("缺 user_id 应返回错误")
	}
	if n := len(mock.Sent()); n != 4 {
		t.Fatalf("缺 user_id 不应推送, sent=%d", n)
	}

	// 5. 无设备令牌的用户：正常标记已处理，不报错也不推送
	noTokenUID := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, noTokenUID, "6"+noTokenUID.String()[:10]); err != nil {
		t.Fatal(err)
	}
	e4, err := eventbus.NewEvent(eventbus.TopicMistakeRecognized, map[string]string{
		"mistake_id": uuid.NewString(), "user_id": noTokenUID.String(),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := c.HandleMistakeRecognized(ctx, e4); err != nil {
		t.Fatalf("无令牌用户应正常消费: %v", err)
	}
	if n := len(mock.Sent()); n != 4 {
		t.Fatalf("无令牌用户不应推送, sent=%d", n)
	}
}
