package metering

import (
	"context"
	"sync"
	"testing"
	"time"
)

type fakeInserter struct {
	mu      sync.Mutex
	batches [][]Entry
}

func (f *fakeInserter) InsertBatch(_ context.Context, entries []Entry) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	cp := make([]Entry, len(entries))
	copy(cp, entries)
	f.batches = append(f.batches, cp)
	return nil
}

func (f *fakeInserter) total() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	n := 0
	for _, b := range f.batches {
		n += len(b)
	}
	return n
}

func entry(i int) Entry {
	return Entry{TaskType: "generate_variant", Provider: "deepseek", Model: "deepseek-chat",
		PromptTokens: i, Success: true}
}

func waitFor(t *testing.T, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal("condition not met within 2s")
}

func TestBatchSizeTriggersFlush(t *testing.T) {
	ins := &fakeInserter{}
	m := newMeter(ins, 10, time.Hour) // 关掉 ticker，只测条数触发
	defer m.Close()

	for i := 0; i < 10; i++ {
		m.Record(entry(i))
	}
	waitFor(t, func() bool { return ins.total() == 10 })
}

func TestTickerTriggersFlush(t *testing.T) {
	ins := &fakeInserter{}
	m := newMeter(ins, 100, 20*time.Millisecond) // 不满批，靠 ticker
	defer m.Close()

	m.Record(entry(1))
	m.Record(entry(2))
	waitFor(t, func() bool { return ins.total() == 2 })
}

func TestCloseFlushesRemaining(t *testing.T) {
	ins := &fakeInserter{}
	m := newMeter(ins, 100, time.Hour)

	for i := 0; i < 7; i++ {
		m.Record(entry(i))
	}
	m.Close()
	if got := ins.total(); got != 7 {
		t.Fatalf("after Close got %d entries, want 7", got)
	}
	// Close 幂等
	m.Close()
}

func TestBufferFullDrops(t *testing.T) {
	ins := &fakeInserter{}
	// 极大 batch、极慢 ticker，且塞满 chan：channel cap 1024 + run 协程取走 1 条入 batch
	m := newMeter(ins, 1<<20, time.Hour)
	for i := 0; i < chanCap+100; i++ {
		m.Record(entry(i))
	}
	m.Close()
	if m.Dropped() == 0 {
		t.Fatal("expected drops when buffer is full")
	}
	if got := int64(ins.total()) + m.Dropped(); got != chanCap+100 {
		t.Fatalf("inserted(%d) + dropped(%d) != recorded(%d)", ins.total(), m.Dropped(), chanCap+100)
	}
}

func TestLogInserterDegrade(t *testing.T) {
	// pool=nil 时降级仅日志：Record/Close 不 panic、不阻塞
	m := New(nil)
	m.Record(entry(1))
	m.Close()
}
