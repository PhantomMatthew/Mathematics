package outbox

import (
	"context"
	"errors"
	"fmt"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
)

// capturePublisher 测试用发布器：记录投递内容。
type capturePublisher struct {
	events []eventbus.Event
	topics []string
}

func (c *capturePublisher) Publish(_ context.Context, topic, _ string, e eventbus.Event) error {
	c.topics = append(c.topics, topic)
	c.events = append(c.events, e)
	return nil
}

func drainOutbox(t *testing.T, pool *pgxpool.Pool) {
	t.Helper()
	for i := 0; i < 100; i++ {
		n, err := NewRelay(pool, &capturePublisher{}).flushOnce(context.Background())
		if err != nil {
			t.Fatalf("drain outbox: %v", err)
		}
		if n == 0 {
			return
		}
	}
	t.Fatal("outbox did not drain after 100 batches")
}

func TestRelayFlushSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	drainOutbox(t, pool)

	// 业务侧：同事务写 outbox
	pub := NewPublisher()
	e, err := eventbus.NewEvent(eventbus.TopicMistakeCreated, map[string]string{"mistake_id": "test-123"})
	if err != nil {
		t.Fatal(err)
	}
	e.TraceID = "trace-smoke-1" // 断言 relay 读出并回填（PublishTx 落库，flushOnce 曾漏查该列）
	tx, _ := pool.Begin(ctx)
	if err := pub.PublishTx(ctx, tx, eventbus.TopicMistakeCreated, "u1", e); err != nil {
		t.Fatal(err)
	}
	if err := pub.PublishTx(ctx, tx, eventbus.TopicMistakeCreated, "u1", e); err != nil {
		t.Fatalf("replayed stable event ID must be idempotent: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}

	// relay 投递。共享库下其他测试包可能同时有滞留/并发事件，
	// 因此不断言全局投递数，只断言「本事件被投递且恰好一次」。
	cap := &capturePublisher{}
	relay := NewRelay(pool, cap)
	n, err := relay.flushOnce(ctx)
	if err != nil {
		t.Fatalf("flush: %v", err)
	}
	if n < 1 || !containsEvent(cap.events, e.ID) {
		t.Fatalf("本事件未投递: n=%d want event_id=%s", n, e.ID)
	}
	for _, ev := range cap.events {
		if ev.ID == e.ID && ev.TraceID != e.TraceID {
			t.Fatalf("TraceID 未回填: got %q want %q", ev.TraceID, e.TraceID)
		}
	}

	// 已投递不再重复
	cap2 := &capturePublisher{}
	if _, err := NewRelay(pool, cap2).flushOnce(ctx); err != nil {
		t.Fatalf("flush2: %v", err)
	}
	if containsEvent(cap2.events, e.ID) {
		t.Fatal("事件被重复投递")
	}

	// 清理
	if _, err := pool.Exec(ctx, `DELETE FROM outbox_events WHERE event_id = $1`, e.ID); err != nil {
		t.Fatal(err)
	}
}

func containsEvent(events []eventbus.Event, id string) bool {
	for _, ev := range events {
		if ev.ID == id {
			return true
		}
	}
	return false
}

// flakyPublisher 按 event_id 对指定事件失败一次后放行（模拟瞬时故障）。
type flakyPublisher struct {
	failIDs map[string]int // 剩余失败次数
	cap     capturePublisher
}

func (f *flakyPublisher) Publish(ctx context.Context, topic, key string, e eventbus.Event) error {
	if f.failIDs[e.ID] > 0 {
		f.failIDs[e.ID]--
		return errors.New("transient publish failure")
	}
	return f.cap.Publish(ctx, topic, key, e)
}

// 失败路径：瞬时故障事件 attempt_count++ 留在队列（published_at 仍为 NULL），
// 不再阻塞批内后续事件；故障恢复后下轮重投成功，每事件恰好投递一次。
func TestRelayFlushFailurePathSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	drainOutbox(t, pool)

	pub := NewPublisher()
	// 关键次序：先落待失败事件，再落正常事件（失败者在 batch 前部）
	failE, _ := eventbus.NewEvent(eventbus.TopicMistakeCreated, map[string]string{"case": "fail-then-retry"})
	okE, _ := eventbus.NewEvent(eventbus.TopicMistakeCreated, map[string]string{"case": "normal"})
	for _, e := range []eventbus.Event{failE, okE} {
		if err := pub.Publish(ctx, pool, eventbus.TopicMistakeCreated, "u-fail", e); err != nil {
			t.Fatal(err)
		}
		time.Sleep(2 * time.Millisecond) // 保证 occurred_at 次序
	}

	fp := &flakyPublisher{failIDs: map[string]int{failE.ID: 1}}
	relay := NewRelay(pool, fp)

	// 第一轮：失败事件不阻塞批内后续——okE 本轮即投递，failE 计数重试（不返回 error）
	if _, err = relay.flushOnce(ctx); err != nil {
		t.Fatalf("第一轮 flush 不应返回 error（失败事件仅计数重试）: %v", err)
	}
	var publishedCount int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_id = $1 AND published_at IS NOT NULL`, failE.ID).Scan(&publishedCount); err != nil {
		t.Fatal(err)
	}
	if publishedCount != 0 {
		t.Fatal("投递失败的事件不得标记 published_at")
	}

	// 第二轮（故障已恢复）：失败事件重投成功，且全部事件恰好各投递一次
	if _, err := relay.flushOnce(ctx); err != nil {
		t.Fatalf("第二轮 flush: %v", err)
	}
	countByID := map[string]int{}
	for _, e := range fp.cap.events {
		countByID[e.ID]++
	}
	if countByID[failE.ID] != 1 || countByID[okE.ID] != 1 {
		t.Fatalf("每事件应恰好投递一次, got %v", countByID)
	}
}

// 多实例并发：两个 relay（模拟双实例）并发 flush 同一批事件，
// SKIP LOCKED 保证每事件恰好投递一次（不重复发 Kafka）。
func TestRelayMultiInstanceSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	drainOutbox(t, pool)

	pub := NewPublisher()
	marker := "multi-" + uuid.New().String()[:8]
	var ids []string
	for i := 0; i < 20; i++ {
		e, _ := eventbus.NewEvent(eventbus.TopicMistakeCreated, map[string]string{"marker": marker, "i": fmt.Sprint(i)})
		if err := pub.Publish(ctx, pool, eventbus.TopicMistakeCreated, "u-multi", e); err != nil {
			t.Fatal(err)
		}
		ids = append(ids, e.ID)
	}

	// 两个 relay 共享同一 publisher 记录器（须并发安全）
	shared := &syncCapturePublisher{}
	r1, r2 := NewRelay(pool, shared), NewRelay(pool, shared)
	// 小批次强制多轮交错：每轮 5 条，双实例并发抢锁
	r1.batchSize, r2.batchSize = 5, 5
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ { // 每实例各跑 4 轮，覆盖 20 条
		wg.Add(2)
		go func() { defer wg.Done(); _, _ = r1.flushOnce(ctx) }()
		go func() { defer wg.Done(); _, _ = r2.flushOnce(ctx) }()
	}
	wg.Wait()

	countByID := map[string]int{}
	for _, e := range shared.events() {
		countByID[e.ID]++
	}
	for _, id := range ids {
		if countByID[id] > 1 {
			t.Fatalf("事件 %s 被投递 %d 次（SKIP LOCKED 失效）", id, countByID[id])
		}
	}
	// 全部 20 条最终都投递（可能个别轮次因锁竞争少拿，再补一轮）
	_, _ = r1.flushOnce(ctx)
	countByID = map[string]int{}
	for _, e := range shared.events() {
		countByID[e.ID]++
	}
	for _, id := range ids {
		if countByID[id] != 1 {
			t.Fatalf("事件 %s 最终投递 %d 次, want 1", id, countByID[id])
		}
	}
}

// syncCapturePublisher 并发安全的投递记录器。
type syncCapturePublisher struct {
	mu sync.Mutex
	es []eventbus.Event
}

func (s *syncCapturePublisher) Publish(_ context.Context, _ string, _ string, e eventbus.Event) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.es = append(s.es, e)
	return nil
}

func (s *syncCapturePublisher) events() []eventbus.Event {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]eventbus.Event(nil), s.es...)
}

// alwaysFailPublisher 对指定事件恒失败（毒消息），其余事件记录投递。
type alwaysFailPublisher struct {
	failIDs map[string]bool
	calls   map[string]int // 每事件被尝试投递次数
}

func (a *alwaysFailPublisher) Publish(_ context.Context, _ string, _ string, e eventbus.Event) error {
	if a.calls == nil {
		a.calls = map[string]int{}
	}
	a.calls[e.ID]++
	if a.failIDs[e.ID] {
		return errors.New("permanent publish failure")
	}
	return nil
}

// 毒消息不阻塞：第一条事件恒失败，其后事件照常投递；失败事件仅 attempt_count++。
func TestRelayPoisonMessageSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	drainOutbox(t, pool)

	pub := NewPublisher()
	poison, _ := eventbus.NewEvent(eventbus.TopicMistakeCreated, map[string]string{"case": "poison"})
	ok, _ := eventbus.NewEvent(eventbus.TopicMistakeCreated, map[string]string{"case": "behind-poison"})
	for _, e := range []eventbus.Event{poison, ok} {
		if err := pub.Publish(ctx, pool, eventbus.TopicMistakeCreated, "u-poison", e); err != nil {
			t.Fatal(err)
		}
		time.Sleep(2 * time.Millisecond) // 保证 occurred_at 次序，毒消息排在批首
	}
	defer func() {
		pool.Exec(ctx, `DELETE FROM outbox_events WHERE event_id IN ($1, $2)`, poison.ID, ok.ID)
	}()

	af := &alwaysFailPublisher{failIDs: map[string]bool{poison.ID: true}}
	relay := NewRelay(pool, af)

	if _, err := relay.flushOnce(ctx); err != nil {
		t.Fatalf("毒消息不得使 flush 返回 error: %v", err)
	}
	if af.calls[ok.ID] != 1 {
		t.Fatalf("毒消息阻塞了后续事件: ok 被投递 %d 次, want 1", af.calls[ok.ID])
	}
	var published, dead int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FILTER (WHERE published_at IS NOT NULL),
		        count(*) FILTER (WHERE dead_at IS NOT NULL)
		 FROM outbox_events WHERE event_id = $1`, poison.ID).Scan(&published, &dead); err != nil {
		t.Fatal(err)
	}
	if published != 0 || dead != 0 {
		t.Fatalf("首轮后毒消息应仍在重试中: published=%d dead=%d", published, dead)
	}
	var attempts int
	if err := pool.QueryRow(ctx,
		`SELECT attempt_count FROM outbox_events WHERE event_id = $1`, poison.ID).Scan(&attempts); err != nil {
		t.Fatal(err)
	}
	if attempts != 1 {
		t.Fatalf("毒消息 attempt_count=%d, want 1", attempts)
	}
}

// 超限置死：恒失败事件跑 maxAttempts 轮后 dead_at 非空，且不再出现在后续批。
func TestRelayDeadLetterSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	drainOutbox(t, pool)

	pub := NewPublisher()
	e, _ := eventbus.NewEvent(eventbus.TopicMistakeCreated, map[string]string{"case": "dead-letter"})
	if err := pub.Publish(ctx, pool, eventbus.TopicMistakeCreated, "u-dead", e); err != nil {
		t.Fatal(err)
	}
	defer func() {
		pool.Exec(ctx, `DELETE FROM outbox_events WHERE event_id = $1`, e.ID)
	}()

	af := &alwaysFailPublisher{failIDs: map[string]bool{e.ID: true}}
	relay := NewRelay(pool, af)
	relay.maxAttempts = 3 // 测试用小上限

	for i := 0; i < relay.maxAttempts+1; i++ {
		if _, err := relay.flushOnce(ctx); err != nil {
			t.Fatalf("第 %d 轮 flush: %v", i+1, err)
		}
	}
	var deadAt *time.Time
	if err := pool.QueryRow(ctx,
		`SELECT dead_at FROM outbox_events WHERE event_id = $1`, e.ID).Scan(&deadAt); err != nil {
		t.Fatal(err)
	}
	if deadAt == nil {
		t.Fatalf("连续 %d 次失败后事件应置 dead_at 死信", relay.maxAttempts)
	}
	if got := af.calls[e.ID]; got != relay.maxAttempts {
		t.Fatalf("置死后事件仍被投递: 共尝试 %d 次, want %d", got, relay.maxAttempts)
	}
	// 再跑一轮：死信事件不得再进入批（publisher 调用数不变）
	if _, err := relay.flushOnce(ctx); err != nil {
		t.Fatal(err)
	}
	if got := af.calls[e.ID]; got != relay.maxAttempts {
		t.Fatalf("死信事件被重复投递: 共 %d 次", got)
	}
}
