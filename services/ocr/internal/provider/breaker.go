package provider

// OCR provider 熔断器：连续可重试类故障（网络错误/5xx/429）达到阈值后打开，
// 冷却期内直接拒绝，冷却后半开探针决定闭合或重开（ARCHITECTURE.md §2）。

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"time"
)

// ErrCircuitOpen 熔断器打开（含半开探针占用）时的拒绝错误。
// 调用方可用 errors.Is 区分：该错误不重试、不计入 provider 故障。
var ErrCircuitOpen = errors.New("ocr provider 熔断中")

// 熔断器三态。
const (
	breakerClosed   = iota // 闭合：正常放行
	breakerOpen            // 打开：冷却期内直接拒绝
	breakerHalfOpen        // 半开：放行 1 次探针
)

// BreakerOption 可选配置（函数选项模式）。
type BreakerOption func(*Breaker)

// WithFailureThreshold 连续可重试故障达到 n 次后打开熔断器（默认 3）。
func WithFailureThreshold(n int) BreakerOption {
	return func(b *Breaker) { b.threshold = n }
}

// WithCooldown 熔断打开后的冷却期（默认 60s），过后进入半开。
func WithCooldown(d time.Duration) BreakerOption {
	return func(b *Breaker) { b.cooldown = d }
}

// WithClock 注入时钟（测试用，避免真实 sleep）。
func WithClock(now func() time.Time) BreakerOption {
	return func(b *Breaker) { b.now = now }
}

// Breaker 包装任意 OcrProvider 实现熔断状态机，并发安全。
type Breaker struct {
	inner     OcrProvider
	threshold int
	cooldown  time.Duration
	now       func() time.Time

	mu            sync.Mutex
	state         int
	failures      int       // 连续可重试故障计数（仅闭合态使用）
	openedAt      time.Time // 最近一次进入打开态的时间
	probeInFlight bool      // 半开态探针是否已放行
}

var _ OcrProvider = (*Breaker)(nil)

// NewBreaker 用熔断器包装 p：连续 N 次可重试故障 → 打开；
// 冷却期内直接返回 ErrCircuitOpen；冷却后半开探针，成功闭合复位、失败重开。
// 默认参数与 llm-gateway 路由层熔断器对齐（router.go: 连失败 3 次打开、30s 后半开），
// 运维语义全系统一致。
func NewBreaker(p OcrProvider, opts ...BreakerOption) *Breaker {
	b := &Breaker{
		inner:     p,
		threshold: 3,
		cooldown:  30 * time.Second,
		now:       time.Now,
	}
	for _, opt := range opts {
		opt(b)
	}
	return b
}

// Name 透传底层 provider 名（写进 ocr_tasks.result 的来源标识不受影响）。
func (b *Breaker) Name() string { return b.inner.Name() }

func (b *Breaker) Recognize(ctx context.Context, imageURL string) (*Result, error) {
	if err := b.beforeCall(); err != nil {
		return nil, err
	}
	res, err := b.inner.Recognize(ctx, imageURL)
	b.afterCall(err)
	return res, err
}

// beforeCall 放行或拒绝本次调用。
func (b *Breaker) beforeCall() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	switch b.state {
	case breakerOpen:
		if b.now().Sub(b.openedAt) < b.cooldown {
			return fmt.Errorf("%w: %s 冷却中", ErrCircuitOpen, b.inner.Name())
		}
		// 冷却结束，本次调用作为半开探针放行
		b.state = breakerHalfOpen
		b.probeInFlight = true
		return nil
	case breakerHalfOpen:
		// 探针只允许 1 次并发，其余调用按熔断拒绝
		if b.probeInFlight {
			return fmt.Errorf("%w: %s 半开探针进行中", ErrCircuitOpen, b.inner.Name())
		}
		b.probeInFlight = true
		return nil
	}
	return nil
}

// afterCall 按调用结果推进状态机。
func (b *Breaker) afterCall(err error) {
	b.mu.Lock()
	defer b.mu.Unlock()

	if b.state == breakerHalfOpen {
		b.probeInFlight = false
		if err == nil {
			// 探针成功：闭合并复位计数
			b.state = breakerClosed
			b.failures = 0
		} else {
			// 探针失败：重新打开，冷却期重新计时
			b.state = breakerOpen
			b.openedAt = b.now()
		}
		return
	}

	// 闭合态：只有可重试类故障（网络错误/5xx/429）计入熔断计数，
	// 4xx 业务错误不计入也不复位；成功则复位。
	if err == nil {
		b.failures = 0
		return
	}
	var retryable *RetryableError
	if !errors.As(err, &retryable) {
		return
	}
	b.failures++
	if b.failures >= b.threshold {
		b.state = breakerOpen
		b.openedAt = b.now()
	}
}
