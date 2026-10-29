package provider_test

// 熔断器状态机单测：fake provider 注入故障序列 + 可注入时钟，
// 覆盖 闭合→打开→拒绝→半开→闭合/重开 全流程。

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/phantommatthew/mathematics/services/ocr/internal/provider"
)

// fakeProvider 按脚本返回故障队列；队列耗尽后一律成功。
// block 非空时 Recognize 会阻塞等待，用于构造进行中的探针。
type fakeProvider struct {
	mu    sync.Mutex
	queue []error
	calls int
	block chan struct{}
}

func (f *fakeProvider) Name() string { return "fake" }

func (f *fakeProvider) Recognize(_ context.Context, _ string) (*provider.Result, error) {
	f.mu.Lock()
	f.calls++
	block := f.block
	var err error
	if len(f.queue) > 0 {
		err = f.queue[0]
		f.queue = f.queue[1:]
	}
	f.mu.Unlock()
	if block != nil {
		<-block
	}
	if err != nil {
		return nil, err
	}
	return &provider.Result{Text: "ok"}, nil
}

func (f *fakeProvider) callCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.calls
}

// 可重试 / 不可重试故障样本。
var (
	errRetryable = &provider.RetryableError{Err: errors.New("mathpix status 503")}
	errBusiness  = errors.New("mathpix status 400: bad image") // 4xx 业务错误
)

// manualClock 手动推进的时钟，避免测试真实 sleep。
type manualClock struct{ t time.Time }

func (c *manualClock) now() time.Time          { return c.t }
func (c *manualClock) advance(d time.Duration) { c.t = c.t.Add(d) }

func newBreaker(fake *fakeProvider, clk *manualClock) *provider.Breaker {
	return provider.NewBreaker(fake,
		provider.WithFailureThreshold(3),
		provider.WithCooldown(60*time.Second),
		provider.WithClock(clk.now))
}

func recognize(b *provider.Breaker) error {
	_, err := b.Recognize(context.Background(), "https://img.example.com/q.png")
	return err
}

// 全状态机：连续 3 次可重试故障 → 打开 → 冷却期拒绝 → 半开探针成功 → 闭合并复位。
func TestBreakerOpenRejectHalfOpenClose(t *testing.T) {
	fake := &fakeProvider{queue: []error{errRetryable, errRetryable, errRetryable}}
	clk := &manualClock{t: time.Now()}
	b := newBreaker(fake, clk)

	// 前 3 次调用穿透并触发熔断
	for i := 0; i < 3; i++ {
		if err := recognize(b); !errors.Is(err, errRetryable.Err) {
			t.Fatalf("第 %d 次应穿透返回可重试错误: %v", i+1, err)
		}
	}
	// 打开：冷却期内直接拒绝，且不再调用底层 provider
	if err := recognize(b); !errors.Is(err, provider.ErrCircuitOpen) {
		t.Fatalf("熔断后应返回 ErrCircuitOpen: %v", err)
	}
	clk.advance(59 * time.Second)
	if err := recognize(b); !errors.Is(err, provider.ErrCircuitOpen) {
		t.Fatalf("冷却未满应继续拒绝: %v", err)
	}
	if got := fake.callCount(); got != 3 {
		t.Fatalf("熔断期间不应调用底层 provider, calls=%d", got)
	}

	// 冷却结束：半开探针放行，成功则闭合
	clk.advance(2 * time.Second) // 累计 61s
	if err := recognize(b); err != nil {
		t.Fatalf("半开探针应放行并成功: %v", err)
	}
	if got := fake.callCount(); got != 4 {
		t.Fatalf("探针应真实调用底层 provider, calls=%d", got)
	}
	// 闭合后计数已复位：再来 2 次可重试故障不应熔断
	fake.queue = []error{errRetryable, errRetryable}
	_ = recognize(b)
	_ = recognize(b)
	if err := recognize(b); err != nil {
		t.Fatalf("计数复位后未满阈值应正常放行: %v", err)
	}
}

// 半开探针失败 → 重新打开，冷却期重新计时；再次半开成功 → 闭合。
func TestBreakerHalfOpenProbeFailureReopens(t *testing.T) {
	fake := &fakeProvider{queue: []error{
		errRetryable, errRetryable, errRetryable, // 触发打开
		errRetryable, // 第一次探针失败 → 重开
	}}
	clk := &manualClock{t: time.Now()}
	b := newBreaker(fake, clk)

	for i := 0; i < 3; i++ {
		_ = recognize(b)
	}
	clk.advance(61 * time.Second)
	if err := recognize(b); !errors.Is(err, errRetryable.Err) {
		t.Fatalf("探针失败应透传原始错误: %v", err)
	}
	// 重开：冷却重新计时，立刻再调应拒绝
	if err := recognize(b); !errors.Is(err, provider.ErrCircuitOpen) {
		t.Fatalf("探针失败后应重新打开: %v", err)
	}
	clk.advance(59 * time.Second)
	if err := recognize(b); !errors.Is(err, provider.ErrCircuitOpen) {
		t.Fatalf("重开后冷却期重新计时: %v", err)
	}
	// 再次冷却结束，探针成功 → 闭合
	clk.advance(2 * time.Second)
	if err := recognize(b); err != nil {
		t.Fatalf("第二次探针应成功闭合: %v", err)
	}
}

// 4xx 业务错误不计入熔断计数，也不复位已有计数。
func TestBreakerBusinessErrorNotCounted(t *testing.T) {
	fake := &fakeProvider{queue: []error{
		errBusiness, errBusiness, errBusiness, errBusiness, // 再多 4xx 也不熔断
		errRetryable, errRetryable,
		errBusiness,  // 不复位计数
		errRetryable, // 第 3 次可重试故障 → 打开
	}}
	clk := &manualClock{t: time.Now()}
	b := newBreaker(fake, clk)

	for i := 0; i < 4; i++ {
		if err := recognize(b); !errors.Is(err, errBusiness) {
			t.Fatalf("4xx 应原样透传: %v", err)
		}
	}
	for i := 0; i < 4; i++ {
		_ = recognize(b) // 2 retryable + 1 business + 1 retryable
	}
	if err := recognize(b); !errors.Is(err, provider.ErrCircuitOpen) {
		t.Fatalf("累计 3 次可重试故障后应熔断: %v", err)
	}
	if got := fake.callCount(); got != 8 {
		t.Fatalf("前 8 次都应穿透, calls=%d", got)
	}
}

// 成功调用复位连续故障计数。
func TestBreakerSuccessResetsCounter(t *testing.T) {
	fake := &fakeProvider{queue: []error{
		errRetryable, errRetryable,
		nil, // 成功 → 复位
		errRetryable, errRetryable,
	}}
	clk := &manualClock{t: time.Now()}
	b := newBreaker(fake, clk)

	for i := 0; i < 5; i++ {
		_ = recognize(b)
	}
	if err := recognize(b); err != nil {
		t.Fatalf("计数被成功复位，不应熔断: %v", err)
	}
}

// Name 透传底层 provider 名。
func TestBreakerNamePassthrough(t *testing.T) {
	b := provider.NewBreaker(&fakeProvider{})
	if b.Name() != "fake" {
		t.Fatalf("Name 应透传: %q", b.Name())
	}
}

// 并发安全：多 goroutine 混跑（配合 -race 验证），半开态探针至多放行 1 次。
func TestBreakerConcurrentSafe(t *testing.T) {
	fake := &fakeProvider{queue: []error{errRetryable, errRetryable, errRetryable}}
	clk := &manualClock{t: time.Now()}
	b := newBreaker(fake, clk)

	var wg sync.WaitGroup
	for i := 0; i < 32; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_ = recognize(b)
		}()
	}
	wg.Wait()

	// 让探针在底层调用内阻塞，验证探针进行中其余并发调用被拒绝
	release := make(chan struct{})
	fake.mu.Lock()
	fake.block = release
	fake.mu.Unlock()

	clk.advance(61 * time.Second)
	probeDone := make(chan error, 1)
	go func() { probeDone <- recognize(b) }()
	// 等探针真正进入底层调用
	for fake.callCount() != 4 {
		time.Sleep(time.Millisecond)
	}
	var wg2 sync.WaitGroup
	for i := 0; i < 16; i++ {
		wg2.Add(1)
		go func() {
			defer wg2.Done()
			if err := recognize(b); !errors.Is(err, provider.ErrCircuitOpen) {
				t.Errorf("探针进行中其余调用应被拒绝: %v", err)
			}
		}()
	}
	wg2.Wait()
	if got := fake.callCount(); got != 4 {
		t.Fatalf("探针进行中不应有额外穿透, calls=%d", got)
	}

	// 释放探针：成功闭合，后续并发调用正常放行
	close(release)
	if err := <-probeDone; err != nil {
		t.Fatalf("探针应成功: %v", err)
	}
	var wg3 sync.WaitGroup
	for i := 0; i < 16; i++ {
		wg3.Add(1)
		go func() {
			defer wg3.Done()
			if err := recognize(b); err != nil {
				t.Errorf("闭合后应正常放行: %v", err)
			}
		}()
	}
	wg3.Wait()
}

// 熔断错误可区分且不等于可重试错误（调用方不应回队重试）。
func TestBreakerOpenErrorClassification(t *testing.T) {
	fake := &fakeProvider{queue: []error{errRetryable, errRetryable, errRetryable}}
	b := provider.NewBreaker(fake)
	for i := 0; i < 3; i++ {
		_ = recognize(b)
	}
	err := recognize(b)
	if !errors.Is(err, provider.ErrCircuitOpen) {
		t.Fatalf("应可用 errors.Is 区分熔断错误: %v", err)
	}
	var retryable *provider.RetryableError
	if errors.As(err, &retryable) {
		t.Fatalf("熔断错误不应归类为可重试: %v", err)
	}
	_ = fmt.Sprint(err) // 错误信息可读
}
