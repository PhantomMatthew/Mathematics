// Package metering 异步批量落 llm_usage_logs（ARCHITECTURE.md §9.2「每次调用落 llm_usage_logs」）。
// 设计要点：
//   - Record 非阻塞，调用链路不被写库拖慢；缓冲满时丢弃并计数（计量可丢，业务不可堵）
//   - 后台协程批量 flush：满 batchSize 条或每 flushInterval 一次
//   - Close 做进程退出前的最终 flush
//   - 未配置 DATABASE_URL 时（pool=nil）降级为仅日志，不影响 Chat 主链路
package metering

import (
	"context"
	"fmt"
	"log"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/services/llmgateway/internal/repo/sqlcdb"
)

const (
	defaultBatchSize     = 100
	defaultFlushInterval = 5 * time.Second
	chanCap              = 1024
	flushTimeout         = 10 * time.Second
)

// Entry 一次 LLM 调用的计量记录。
type Entry struct {
	UserID       uuid.UUID
	HasUser      bool // Metadata["user_id"] 缺失/非法时为匿名调用
	TaskType     string
	Provider     string
	Model        string
	PromptTokens int
	OutputTokens int
	CostMicroUSD int64
	LatencyMs    int64
	Success      bool
}

// Inserter 批量写库抽象，便于单测用 fake。
type Inserter interface {
	InsertBatch(ctx context.Context, entries []Entry) error
}

// pgInserter 同事务批量 INSERT（事务保证一批要么全落要么全不落）。
type pgInserter struct{ pool *pgxpool.Pool }

func (p *pgInserter) InsertBatch(ctx context.Context, entries []Entry) error {
	tx, err := p.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("begin: %w", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	for _, e := range entries {
		uid := pgtype.UUID{Bytes: e.UserID, Valid: e.HasUser}
		err := q.InsertUsageLog(ctx, sqlcdb.InsertUsageLogParams{
			UserID:       uid,
			TaskType:     e.TaskType,
			Provider:     e.Provider,
			Model:        e.Model,
			PromptTokens: int32(e.PromptTokens),
			OutputTokens: int32(e.OutputTokens),
			CostMicroUsd: pgtype.Int8{Int64: e.CostMicroUSD, Valid: true},
			LatencyMs:    pgtype.Int4{Int32: int32(e.LatencyMs), Valid: true},
			Success:      e.Success,
		})
		if err != nil {
			return fmt.Errorf("insert usage log: %w", err)
		}
	}
	return tx.Commit(ctx)
}

// logInserter 无数据库时的降级实现：只打日志。
type logInserter struct{}

func (logInserter) InsertBatch(_ context.Context, entries []Entry) error {
	for _, e := range entries {
		log.Printf("metering(no-db): user=%s task=%s provider=%s model=%s tokens=%d/%d cost=%d latency=%dms success=%v",
			e.UserID, e.TaskType, e.Provider, e.Model, e.PromptTokens, e.OutputTokens, e.CostMicroUSD, e.LatencyMs, e.Success)
	}
	return nil
}

// Meter 并发安全。
type Meter struct {
	ins           Inserter
	ch            chan Entry
	batchSize     int
	flushInterval time.Duration

	done    chan struct{}
	stopped chan struct{}

	mu     sync.Mutex
	closed bool

	droppedMu sync.Mutex
	dropped   int64
}

func New(pool *pgxpool.Pool) *Meter {
	var ins Inserter
	if pool != nil {
		ins = &pgInserter{pool: pool}
	} else {
		ins = logInserter{}
	}
	return newMeter(ins, defaultBatchSize, defaultFlushInterval)
}

func newMeter(ins Inserter, batchSize int, flushInterval time.Duration) *Meter {
	m := &Meter{
		ins:           ins,
		ch:            make(chan Entry, chanCap),
		batchSize:     batchSize,
		flushInterval: flushInterval,
		done:          make(chan struct{}),
		stopped:       make(chan struct{}),
	}
	go m.run()
	return m
}

// Record 非阻塞投递；缓冲满则丢弃（记日志并计数）。
func (m *Meter) Record(e Entry) {
	m.mu.Lock()
	closed := m.closed
	m.mu.Unlock()
	if closed {
		return
	}
	select {
	case m.ch <- e:
	default:
		m.droppedMu.Lock()
		m.dropped++
		d := m.dropped
		m.droppedMu.Unlock()
		if d == 1 || d%1000 == 0 {
			log.Printf("metering: buffer full, dropped %d entries total", d)
		}
	}
}

// Dropped 返回因缓冲满被丢弃的记录数（测试/指标用）。
func (m *Meter) Dropped() int64 {
	m.droppedMu.Lock()
	defer m.droppedMu.Unlock()
	return m.dropped
}

func (m *Meter) run() {
	defer close(m.stopped)
	ticker := time.NewTicker(m.flushInterval)
	defer ticker.Stop()
	batch := make([]Entry, 0, m.batchSize)

	flush := func() {
		if len(batch) == 0 {
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), flushTimeout)
		if err := m.ins.InsertBatch(ctx, batch); err != nil {
			log.Printf("metering: flush %d entries failed: %v", len(batch), err)
		}
		cancel()
		batch = batch[:0]
	}

	for {
		select {
		case e := <-m.ch:
			batch = append(batch, e)
			if len(batch) >= m.batchSize {
				flush()
			}
		case <-ticker.C:
			flush()
		case <-m.done:
			// 退出前排空缓冲
			for {
				select {
				case e := <-m.ch:
					batch = append(batch, e)
				default:
					flush()
					return
				}
			}
		}
	}
}

// Close 触发最终 flush 并等待完成；幂等。
func (m *Meter) Close() {
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return
	}
	m.closed = true
	m.mu.Unlock()
	close(m.done)
	<-m.stopped
}
