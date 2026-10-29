package delayqueue

// 单元测试：用内存 fake 实现 cmdable 接口验证队列逻辑（不依赖真实 Redis，
// miniredis 属新依赖不引入）。真实 Redis 行为见 delayqueue_smoke_test.go。

import (
	"context"
	"errors"
	"sort"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/redis/go-redis/v9"
)

// fakeRedis cmdable 的内存实现：按 key 隔离的 ZSET 与 HASH。
// Eval 仅识别 popScript，按脚本同等语义在锁内原子执行。
type fakeRedis struct {
	mu     sync.Mutex
	zsets  map[string]map[string]float64
	hashes map[string]map[string]string
	ttls   map[string]time.Duration // Expire 记录（验证兜底 TTL 被设置）
}

func newFakeRedis() *fakeRedis {
	return &fakeRedis{
		zsets:  make(map[string]map[string]float64),
		hashes: make(map[string]map[string]string),
		ttls:   make(map[string]time.Duration),
	}
}

func (f *fakeRedis) ZAdd(_ context.Context, key string, members ...redis.Z) *redis.IntCmd {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.zsets[key] == nil {
		f.zsets[key] = make(map[string]float64)
	}
	var added int64
	for _, m := range members {
		member, _ := m.Member.(string)
		if _, ok := f.zsets[key][member]; !ok {
			added++
		}
		f.zsets[key][member] = m.Score
	}
	return redis.NewIntResult(added, nil)
}

func (f *fakeRedis) ZCard(_ context.Context, key string) *redis.IntCmd {
	f.mu.Lock()
	defer f.mu.Unlock()
	return redis.NewIntResult(int64(len(f.zsets[key])), nil)
}

func (f *fakeRedis) ZScore(_ context.Context, key, member string) *redis.FloatCmd {
	f.mu.Lock()
	defer f.mu.Unlock()
	s, ok := f.zsets[key][member]
	if !ok {
		return redis.NewFloatResult(0, redis.Nil)
	}
	return redis.NewFloatResult(s, nil)
}

func (f *fakeRedis) ZRangeWithScores(_ context.Context, key string, start, stop int64) *redis.ZSliceCmd {
	f.mu.Lock()
	defer f.mu.Unlock()
	zs := f.sortedLocked(key)
	if stop < 0 || stop >= int64(len(zs)) {
		stop = int64(len(zs)) - 1
	}
	if start > stop {
		return redis.NewZSliceCmdResult(nil, nil)
	}
	return redis.NewZSliceCmdResult(zs[start:stop+1], nil)
}

func (f *fakeRedis) ZRem(_ context.Context, key string, members ...interface{}) *redis.IntCmd {
	f.mu.Lock()
	defer f.mu.Unlock()
	var n int64
	for _, m := range members {
		member, _ := m.(string)
		if _, ok := f.zsets[key][member]; ok {
			delete(f.zsets[key], member)
			n++
		}
	}
	return redis.NewIntResult(n, nil)
}

func (f *fakeRedis) HSet(_ context.Context, key string, values ...interface{}) *redis.IntCmd {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.hashes[key] == nil {
		f.hashes[key] = make(map[string]string)
	}
	var added int64
	for i := 0; i+1 < len(values); i += 2 {
		field, _ := values[i].(string)
		var val string
		switch v := values[i+1].(type) {
		case string:
			val = v
		case []byte:
			val = string(v)
		}
		if _, ok := f.hashes[key][field]; !ok {
			added++
		}
		f.hashes[key][field] = val
	}
	return redis.NewIntResult(added, nil)
}

func (f *fakeRedis) HDel(_ context.Context, key string, fields ...string) *redis.IntCmd {
	f.mu.Lock()
	defer f.mu.Unlock()
	var n int64
	for _, field := range fields {
		if _, ok := f.hashes[key][field]; ok {
			delete(f.hashes[key], field)
			n++
		}
	}
	return redis.NewIntResult(n, nil)
}

func (f *fakeRedis) Del(_ context.Context, keys ...string) *redis.IntCmd {
	f.mu.Lock()
	defer f.mu.Unlock()
	var n int64
	for _, k := range keys {
		if _, ok := f.zsets[k]; ok {
			delete(f.zsets, k)
			n++
		}
		if _, ok := f.hashes[k]; ok {
			delete(f.hashes, k)
			n++
		}
	}
	return redis.NewIntResult(n, nil)
}

// Eval 模拟 popScript：与 Lua 脚本同等语义，锁内原子完成（对应 Redis 单脚本原子性）。
// 返回 [member, score, payload, ...] 三元组（对应 WITHSCORES 版本脚本）。
func (f *fakeRedis) Eval(_ context.Context, script string, keys []string, args ...interface{}) *redis.Cmd {
	if script != popScript {
		return redis.NewCmdResult(nil, errors.New("fake 仅支持 popScript"))
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	now := toInt64(args[0])
	limit := toInt64(args[1])
	zset, payload := keys[0], keys[1]

	zs := f.sortedLocked(zset)
	var out []interface{}
	for _, z := range zs {
		if z.Score > float64(now) || int64(len(out)/3) >= limit {
			break
		}
		member, _ := z.Member.(string)
		out = append(out, member, strconv.FormatInt(int64(z.Score), 10), f.hashes[payload][member])
		delete(f.zsets[zset], member)
		delete(f.hashes[payload], member)
	}
	return redis.NewCmdResult(out, nil)
}

func (f *fakeRedis) Expire(_ context.Context, key string, expiration time.Duration) *redis.BoolCmd {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.ttls[key] = expiration
	return redis.NewBoolResult(true, nil)
}

// sortedLocked 按 score（同分按 member 字典序，与 Redis 一致）排序，调用方须持锁。
func (f *fakeRedis) sortedLocked(key string) []redis.Z {
	zs := make([]redis.Z, 0, len(f.zsets[key]))
	for m, s := range f.zsets[key] {
		zs = append(zs, redis.Z{Score: s, Member: m})
	}
	sort.Slice(zs, func(i, j int) bool {
		if zs[i].Score != zs[j].Score {
			return zs[i].Score < zs[j].Score
		}
		return zs[i].Member.(string) < zs[j].Member.(string)
	})
	return zs
}

func toInt64(v interface{}) int64 {
	switch n := v.(type) {
	case int:
		return int64(n)
	case int64:
		return n
	case string:
		i, _ := strconv.ParseInt(n, 10, 64)
		return i
	}
	return 0
}

func newTestQueue() (*Queue, *fakeRedis) {
	f := newFakeRedis()
	return newQueue(f, "test:dq"), f
}

func TestPushAndSize(t *testing.T) {
	q, _ := newTestQueue()
	ctx := context.Background()
	at := time.Now().Add(time.Hour)

	if err := q.Push(ctx, "plan-1", at, []byte(`{"user_id":"u1"}`)); err != nil {
		t.Fatal(err)
	}
	if n, _ := q.Size(ctx); n != 1 {
		t.Fatalf("Size 应为 1, got %d", n)
	}
}

func TestPushOverwriteReschedule(t *testing.T) {
	q, f := newTestQueue()
	ctx := context.Background()
	at1 := time.Now().Add(time.Hour)
	at2 := time.Now().Add(2 * time.Hour)

	// 同一 member 重复 Push：score 与 payload 均被覆盖（复习改期语义）
	if err := q.Push(ctx, "plan-1", at1, []byte("v1")); err != nil {
		t.Fatal(err)
	}
	if err := q.Push(ctx, "plan-1", at2, []byte("v2")); err != nil {
		t.Fatal(err)
	}
	if n, _ := q.Size(ctx); n != 1 {
		t.Fatalf("重 Push 不应新增消息, Size=%d", n)
	}
	if got, err := f.ZScore(ctx, q.zsetKey, "plan-1").Result(); err != nil || int64(got) != at2.Unix() {
		t.Fatalf("score 应被覆盖为 at2, got %v err %v", got, err)
	}
	msgs, err := q.Peek(ctx, 10)
	if err != nil || len(msgs) != 1 || msgs[0].At.Unix() != at2.Unix() {
		t.Fatalf("Peek 应为改期后的时间, got %+v err %v", msgs, err)
	}
}

func TestPopDueOnlyDue(t *testing.T) {
	q, _ := newTestQueue()
	ctx := context.Background()
	now := time.Now()

	if err := q.Push(ctx, "due-1", now.Add(-time.Minute), []byte("p1")); err != nil {
		t.Fatal(err)
	}
	if err := q.Push(ctx, "due-2", now, []byte("p2")); err != nil {
		t.Fatal(err)
	}
	if err := q.Push(ctx, "future", now.Add(time.Hour), []byte("p3")); err != nil {
		t.Fatal(err)
	}

	msgs, err := q.PopDue(ctx, now, 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(msgs) != 2 {
		t.Fatalf("未到期消息不应被取出, got %d 条", len(msgs))
	}
	got := map[string]string{}
	for _, m := range msgs {
		got[m.Member] = string(m.Payload)
	}
	if got["due-1"] != "p1" || got["due-2"] != "p2" {
		t.Fatalf("载荷应随消息一并取出: %v", got)
	}

	// 认领后即从队列删除（返回即认领，at-most-once）
	if n, _ := q.Size(ctx); n != 1 {
		t.Fatalf("认领后应剩 1 条未到期, got %d", n)
	}
	msgs, err = q.PopDue(ctx, now, 10)
	if err != nil || len(msgs) != 0 {
		t.Fatalf("再次 PopDue 应为空, got %d err %v", len(msgs), err)
	}
}

func TestPopDueLimit(t *testing.T) {
	q, _ := newTestQueue()
	ctx := context.Background()
	now := time.Now()
	for _, m := range []string{"a", "b", "c"} {
		if err := q.Push(ctx, m, now.Add(-time.Minute), []byte(m)); err != nil {
			t.Fatal(err)
		}
	}
	msgs, err := q.PopDue(ctx, now, 2)
	if err != nil || len(msgs) != 2 {
		t.Fatalf("limit=2 应只取 2 条, got %d err %v", len(msgs), err)
	}
	if n, _ := q.Size(ctx); n != 1 {
		t.Fatalf("应剩 1 条, got %d", n)
	}
}

func TestRemove(t *testing.T) {
	q, f := newTestQueue()
	ctx := context.Background()
	if err := q.Push(ctx, "plan-1", time.Now().Add(time.Hour), []byte("p")); err != nil {
		t.Fatal(err)
	}
	if err := q.Remove(ctx, "plan-1"); err != nil {
		t.Fatal(err)
	}
	if n, _ := q.Size(ctx); n != 0 {
		t.Fatalf("Remove 后应为空, got %d", n)
	}
	if len(f.hashes[q.payloadKey]) != 0 {
		t.Fatal("Remove 应同时删除载荷")
	}
	// 删除不存在 member 不报错
	if err := q.Remove(ctx, "not-exist"); err != nil {
		t.Fatal(err)
	}
}

func TestPeekOrdered(t *testing.T) {
	q, _ := newTestQueue()
	ctx := context.Background()
	now := time.Now()
	if err := q.Push(ctx, "late", now.Add(2*time.Hour), nil); err != nil {
		t.Fatal(err)
	}
	if err := q.Push(ctx, "early", now.Add(time.Hour), nil); err != nil {
		t.Fatal(err)
	}
	msgs, err := q.Peek(ctx, 10)
	if err != nil || len(msgs) != 2 {
		t.Fatalf("Peek: %v %v", msgs, err)
	}
	if msgs[0].Member != "early" || msgs[1].Member != "late" {
		t.Fatalf("Peek 应按触发时间升序: %v", msgs)
	}
	// Peek 不删除
	if n, _ := q.Size(ctx); n != 2 {
		t.Fatalf("Peek 不应消费, Size=%d", n)
	}
}

func TestPushEmptyMember(t *testing.T) {
	q, _ := newTestQueue()
	if err := q.Push(context.Background(), "", time.Now(), nil); err == nil {
		t.Fatal("空 member 应报错")
	}
}

// Push 必须为 payload HASH key 设兜底 TTL（孤儿载荷回收，滑动续期）。
func TestPushSetsPayloadTTL(t *testing.T) {
	q, f := newTestQueue()
	if err := q.Push(context.Background(), "plan-1", time.Now().Add(time.Hour), []byte("p")); err != nil {
		t.Fatal(err)
	}
	if f.ttls[q.payloadKey] != payloadTTL {
		t.Fatalf("payload key 应设兜底 TTL %v, got %v", payloadTTL, f.ttls[q.payloadKey])
	}
}

// PopDue 回填 Message.At（触发时刻 score），供消费方判断延迟。
func TestPopDueFillsAt(t *testing.T) {
	q, _ := newTestQueue()
	ctx := context.Background()
	at := time.Now().Add(-time.Minute).Truncate(time.Second)
	if err := q.Push(ctx, "plan-1", at, []byte("p")); err != nil {
		t.Fatal(err)
	}
	msgs, err := q.PopDue(ctx, time.Now(), 10)
	if err != nil || len(msgs) != 1 {
		t.Fatalf("PopDue: %d err %v", len(msgs), err)
	}
	if !msgs[0].At.Equal(at) {
		t.Fatalf("At 应回填触发时刻: got %v want %v", msgs[0].At, at)
	}
}
