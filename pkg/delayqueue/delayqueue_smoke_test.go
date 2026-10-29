package delayqueue_test

// Redis 冒烟测试（SMOKE_REDIS_ADDR 启用，默认跳过）：
// Push / 重 Push 覆盖（改期）/ 到期 PopDue 取载荷 / 未到期不取 /
// 多实例并发 PopDue 的原子认领（两个 consumer 抢，每条消息只被一方拿到）。
// 隔离：每个测试用独立 key 前缀（时间戳），结束清理全部 key。

import (
	"context"
	"fmt"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/redis/go-redis/v9"

	"github.com/phantommatthew/mathematics/pkg/delayqueue"
)

func smokeRedis(t *testing.T) *redis.Client {
	t.Helper()
	addr := os.Getenv("SMOKE_REDIS_ADDR")
	if addr == "" {
		t.Skip("SMOKE_REDIS_ADDR not set")
	}
	cli := redis.NewClient(&redis.Options{Addr: addr})
	if err := cli.Ping(context.Background()).Err(); err != nil {
		t.Fatalf("ping redis: %v", err)
	}
	t.Cleanup(func() { cli.Close() })
	return cli
}

// testPrefix 生成测试专属 key 前缀并注册清理。
func testPrefix(t *testing.T, cli *redis.Client) string {
	t.Helper()
	prefix := fmt.Sprintf("test:dq:%d", time.Now().UnixNano())
	t.Cleanup(func() {
		cli.Del(context.Background(), prefix+":zset", prefix+":payload")
	})
	return prefix
}

func TestSmokePushPopDue(t *testing.T) {
	cli := smokeRedis(t)
	prefix := testPrefix(t, cli)
	q := delayqueue.New(cli, prefix)
	ctx := context.Background()
	now := time.Now()

	// 未到期不取
	if err := q.Push(ctx, "future", now.Add(time.Hour), []byte("p-future")); err != nil {
		t.Fatal(err)
	}
	msgs, err := q.PopDue(ctx, now, 10)
	if err != nil || len(msgs) != 0 {
		t.Fatalf("未到期不应取出, got %d err %v", len(msgs), err)
	}

	// 到期取出并携带载荷，At 回填触发时刻
	dueAt := now.Add(-time.Second).Truncate(time.Second)
	if err := q.Push(ctx, "due", dueAt, []byte("p-due")); err != nil {
		t.Fatal(err)
	}
	msgs, err = q.PopDue(ctx, now, 10)
	if err != nil || len(msgs) != 1 {
		t.Fatalf("到期应取 1 条, got %d err %v", len(msgs), err)
	}
	if msgs[0].Member != "due" || string(msgs[0].Payload) != "p-due" {
		t.Fatalf("消息内容错误: %+v", msgs[0])
	}
	if !msgs[0].At.Equal(dueAt) {
		t.Fatalf("At 应回填触发时刻: got %v want %v", msgs[0].At, dueAt)
	}

	// payload HASH key 应有兜底 TTL（孤儿载荷回收）
	if ttl, err := cli.TTL(ctx, prefix+":payload").Result(); err != nil || ttl <= 0 {
		t.Fatalf("payload key 应有正 TTL, got %v err %v", ttl, err)
	}

	// 认领即删除（含载荷）：再取为空，payload hash 已清理
	msgs, err = q.PopDue(ctx, now, 10)
	if err != nil || len(msgs) != 0 {
		t.Fatalf("认领后应为空, got %d", len(msgs))
	}
	fields, err := cli.HKeys(ctx, prefix+":payload").Result()
	if err != nil || len(fields) != 1 || fields[0] != "future" {
		t.Fatalf("payload hash 应只剩未到期的 future, got %v err %v", fields, err)
	}
	if n, _ := q.Size(ctx); n != 1 {
		t.Fatalf("应剩 1 条未到期, got %d", n)
	}
}

func TestSmokeRescheduleOverwrite(t *testing.T) {
	cli := smokeRedis(t)
	q := delayqueue.New(cli, testPrefix(t, cli))
	ctx := context.Background()
	at1 := time.Now().Add(time.Hour).Truncate(time.Second)
	at2 := time.Now().Add(2 * time.Hour).Truncate(time.Second)

	// 复习改期：同一 plan_id 重 Push，覆盖而非新增
	if err := q.Push(ctx, "plan-1", at1, []byte("v1")); err != nil {
		t.Fatal(err)
	}
	if err := q.Push(ctx, "plan-1", at2, []byte("v2")); err != nil {
		t.Fatal(err)
	}
	if n, _ := q.Size(ctx); n != 1 {
		t.Fatalf("重 Push 不应新增, Size=%d", n)
	}
	msgs, err := q.Peek(ctx, 10)
	if err != nil || len(msgs) != 1 || !msgs[0].At.Equal(at2) {
		t.Fatalf("应改期到 at2, got %+v err %v", msgs, err)
	}
	// 旧时间不触发，新时间到期时取到的是新载荷
	msgs, err = q.PopDue(ctx, at1.Add(time.Minute), 10)
	if err != nil || len(msgs) != 0 {
		t.Fatalf("旧触发时间不应再生效, got %d", len(msgs))
	}
	msgs, err = q.PopDue(ctx, at2, 10)
	if err != nil || len(msgs) != 1 || string(msgs[0].Payload) != "v2" {
		t.Fatalf("新时间应取到新载荷, got %+v err %v", msgs, err)
	}
}

func TestSmokeConcurrentClaim(t *testing.T) {
	cli := smokeRedis(t)
	prefix := testPrefix(t, cli)
	q1 := delayqueue.New(cli, prefix)
	ctx := context.Background()
	now := time.Now()

	const total = 50
	for i := 0; i < total; i++ {
		member := fmt.Sprintf("m-%03d", i)
		if err := q1.Push(ctx, member, now.Add(-time.Second), []byte(member)); err != nil {
			t.Fatal(err)
		}
	}

	// 两个 consumer（各自独立连接，模拟两个服务实例）同时抢同一批消息
	cli2 := redis.NewClient(&redis.Options{Addr: cli.Options().Addr})
	defer cli2.Close()
	q2 := delayqueue.New(cli2, prefix)

	var mu sync.Mutex
	claimed := map[string]int{}
	start := make(chan struct{})
	var wg sync.WaitGroup
	for _, qq := range []*delayqueue.Queue{q1, q2} {
		wg.Add(1)
		go func(consumer *delayqueue.Queue) {
			defer wg.Done()
			<-start
			for {
				msgs, err := consumer.PopDue(ctx, now, 7)
				if err != nil {
					t.Errorf("PopDue: %v", err)
					return
				}
				if len(msgs) == 0 {
					return
				}
				mu.Lock()
				for _, m := range msgs {
					claimed[m.Member]++
				}
				mu.Unlock()
			}
		}(qq)
	}
	close(start)
	wg.Wait()

	if len(claimed) != total {
		t.Fatalf("应认领全部 %d 条, got %d", total, len(claimed))
	}
	for m, n := range claimed {
		if n != 1 {
			t.Fatalf("消息 %s 被认领 %d 次（应恰好 1 次）", m, n)
		}
	}
	if n, _ := q1.Size(ctx); n != 0 {
		t.Fatalf("队列应已清空, Size=%d", n)
	}
}
