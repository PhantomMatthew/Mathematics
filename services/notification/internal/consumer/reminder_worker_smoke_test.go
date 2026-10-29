package consumer_test

// 复习提醒 worker Redis 冒烟测试（SMOKE_REDIS_ADDR 启用，默认跳过）：
// 真实 Redis Push 到期消息 → worker tick → MockProvider 收到推送。
// deliverer 注入为直连 Provider（绕过 PG push_tokens 查询，该路径已被
// consumer_smoke_test.go 的 PG 冒烟覆盖）。Redis key 用测试专属前缀并清理。

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/redis/go-redis/v9"

	"github.com/phantommatthew/mathematics/pkg/delayqueue"
	"github.com/phantommatthew/mathematics/services/notification/internal/consumer"
	"github.com/phantommatthew/mathematics/services/notification/internal/server"
)

func smokeRedisAddr(t *testing.T) string {
	t.Helper()
	addr := os.Getenv("SMOKE_REDIS_ADDR")
	if addr == "" {
		t.Skip("SMOKE_REDIS_ADDR not set")
	}
	return addr
}

// directDeliverer 绕过 PG 直接按 uid 调 Provider（测试注入）。
func directDeliverer(provider server.Provider) func(context.Context, uuid.UUID, string, string, map[string]string) (int32, int32, error) {
	return func(ctx context.Context, uid uuid.UUID, title, body string, data map[string]string) (int32, int32, error) {
		if err := provider.Send(ctx, server.PushMessage{
			Platform: "ios", Token: "test-token-" + uid.String()[:8],
			Title: title, Body: body, Data: data,
		}); err != nil {
			return 0, 1, nil
		}
		return 1, 0, nil
	}
}

func TestReminderWorkerSmoke(t *testing.T) {
	addr := smokeRedisAddr(t)
	ctx := context.Background()
	rdb := redis.NewClient(&redis.Options{Addr: addr})
	defer rdb.Close()
	if err := rdb.Ping(ctx).Err(); err != nil {
		t.Fatalf("ping redis: %v", err)
	}

	prefix := fmt.Sprintf("test:reminder:%d", time.Now().UnixNano())
	defer rdb.Del(ctx, prefix+":zset", prefix+":payload")
	q := delayqueue.New(rdb, prefix)

	// Push 一条已到期的复习提醒（review-svc 生产侧等价动作）
	uid, planID := uuid.New(), uuid.New()
	payload, err := json.Marshal(map[string]string{
		"plan_id": planID.String(), "user_id": uid.String(),
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := q.Push(ctx, planID.String(), time.Now().Add(-time.Second), payload); err != nil {
		t.Fatal(err)
	}
	// 未到期消息不应被消费
	futurePlanID := uuid.New()
	if err := q.Push(ctx, futurePlanID.String(), time.Now().Add(time.Hour), payload); err != nil {
		t.Fatal(err)
	}

	mock := server.NewMockProvider()
	w := consumer.NewReminderWorker(nil, mock, q, consumer.WithReminderDeliverer(directDeliverer(mock)))

	// 单 tick：到期消息 → Provider 收到推送
	if err := w.Tick(ctx); err != nil {
		t.Fatalf("Tick: %v", err)
	}
	sent := mock.Sent()
	if len(sent) != 1 {
		t.Fatalf("应推送 1 条, got %d", len(sent))
	}
	if sent[0].Title != "复习提醒" || sent[0].Body != "你有错题到复习时间了" {
		t.Fatalf("文案错误: %+v", sent[0])
	}
	if sent[0].Data["route"] != "/review/today" || sent[0].Data["plan_id"] != planID.String() {
		t.Fatalf("跳转载荷错误: %v", sent[0].Data)
	}
	// 已认领：再 tick 不重复推送
	if err := w.Tick(ctx); err != nil {
		t.Fatal(err)
	}
	if n := len(mock.Sent()); n != 1 {
		t.Fatalf("重复 tick 不应再推送, sent=%d", n)
	}

	// Run 轮询闭环：再 Push 一条到期消息，worker 循环应在间隔内消费
	payload2, _ := json.Marshal(map[string]string{
		"plan_id": uuid.NewString(), "user_id": uid.String(),
	})
	if err := q.Push(ctx, uuid.NewString(), time.Now().Add(-time.Second), payload2); err != nil {
		t.Fatal(err)
	}
	w2 := consumer.NewReminderWorker(nil, mock, q,
		consumer.WithReminderDeliverer(directDeliverer(mock)),
		consumer.WithReminderInterval(50*time.Millisecond))
	runCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	go w2.Run(runCtx)
	deadline := time.Now().Add(3 * time.Second)
	for len(mock.Sent()) < 2 && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	if n := len(mock.Sent()); n != 2 {
		t.Fatalf("Run 轮询应消费第 2 条, sent=%d", n)
	}
}
