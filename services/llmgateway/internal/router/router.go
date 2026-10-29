// Package router 按任务类型路由到 provider，含熔断与降级（ARCHITECTURE.md §9.2）。
// 配置存 Nacos 热更新；本地开发用 YAML 文件（config.example.yaml）。
package router

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"sync"
	"time"

	"github.com/sony/gobreaker"

	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
)

// ModelRef 配置中的一条候选：provider/model。
type ModelRef struct {
	Provider string `yaml:"provider"`
	Model    string `yaml:"model"`
}

type Route struct {
	Primary  ModelRef `yaml:"primary"`
	Fallback ModelRef `yaml:"fallback"`
}

type Config struct {
	Routes map[string]Route `yaml:"routes"`
}

// Router 并发安全；熔断器按 provider 粒度维护。
type Router struct {
	providers map[string]provider.Provider
	routes    map[string]Route
	mu        sync.RWMutex
	breakers  map[string]*gobreaker.CircuitBreaker
}

func New(providers map[string]provider.Provider, cfg Config) *Router {
	return &Router{
		providers: providers,
		routes:    cfg.Routes,
		breakers:  make(map[string]*gobreaker.CircuitBreaker),
	}
}

// UpdateRoutes 由 Nacos 配置监听回调原子替换路由表。
func (r *Router) UpdateRoutes(routes map[string]Route) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.routes = routes
}

func (r *Router) Route(taskType string) (Route, bool) {
	r.mu.RLock()
	defer r.mu.RUnlock()
	rt, ok := r.routes[taskType]
	return rt, ok
}

// ModelPrice 按 provider + model 查单价（计量/成本估算用）。
func (r *Router) ModelPrice(providerName, model string) (provider.ModelInfo, bool) {
	r.mu.RLock()
	p, ok := r.providers[providerName]
	r.mu.RUnlock()
	if !ok {
		return provider.ModelInfo{}, false
	}
	for _, m := range p.Models() {
		if m.ID == model {
			return m, true
		}
	}
	return provider.ModelInfo{}, false
}

// RouteStatus 单条路由的运维视图（ListRoutes RPC 用）。
type RouteStatus struct {
	TaskType        string
	Primary         ModelRef
	Fallback        ModelRef
	PrimaryCircuit  string // closed / open / half-open
	FallbackCircuit string
}

// Snapshot 返回当前路由表与各候选熔断状态（按 task_type 排序，保证输出稳定）。
// 熔断器是懒创建的，未创建过的候选视为 closed。
func (r *Router) Snapshot() []RouteStatus {
	r.mu.RLock()
	defer r.mu.RUnlock()
	out := make([]RouteStatus, 0, len(r.routes))
	for tt, rt := range r.routes {
		rs := RouteStatus{TaskType: tt, Primary: rt.Primary, Fallback: rt.Fallback}
		if cb, ok := r.breakers[rt.Primary.Provider]; ok {
			rs.PrimaryCircuit = cb.State().String()
		} else {
			rs.PrimaryCircuit = gobreaker.StateClosed.String()
		}
		if rt.Fallback.Provider != "" {
			if cb, ok := r.breakers[rt.Fallback.Provider]; ok {
				rs.FallbackCircuit = cb.State().String()
			} else {
				rs.FallbackCircuit = gobreaker.StateClosed.String()
			}
		}
		out = append(out, rs)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].TaskType < out[j].TaskType })
	return out
}

func (r *Router) breakerFor(name string) *gobreaker.CircuitBreaker {
	r.mu.Lock()
	defer r.mu.Unlock()
	cb, ok := r.breakers[name]
	if !ok {
		cb = gobreaker.NewCircuitBreaker(gobreaker.Settings{
			Name:        name,
			MaxRequests: 3, // 半开状态探测请求数
			Interval:    60 * time.Second,
			Timeout:     30 * time.Second, // 熔断打开后进入半开的等待
			ReadyToTrip: func(counts gobreaker.Counts) bool {
				return counts.ConsecutiveFailures >= 3
			},
		})
		r.breakers[name] = cb
	}
	return cb
}

// Chat 执行一次带路由/熔断/降级的调用。
// excludeProvider 实现交叉验证硬约束：验证任务的 provider 必须 ≠ 生成方。
func (r *Router) Chat(ctx context.Context, taskType, excludeProvider string, req provider.ChatRequest) (*provider.ChatResponse, string, bool, error) {
	rt, ok := r.Route(taskType)
	if !ok {
		return nil, "", false, fmt.Errorf("no route for task type %q", taskType)
	}

	candidates := []ModelRef{rt.Primary, rt.Fallback}
	var lastErr error
	for i, ref := range candidates {
		if ref.Provider == excludeProvider {
			continue
		}
		p, ok := r.providers[ref.Provider]
		if !ok {
			lastErr = fmt.Errorf("provider %q not configured", ref.Provider)
			continue
		}
		cb := r.breakerFor(ref.Provider)
		// 4xx 业务错误（非 RetryableError）不计入熔断计数：包装层把它经 bizErr 旁路带出、
		// 给 breaker 返回 nil——业务错误是请求侧问题，provider 本身健康，计入
		// ConsecutiveFailures 会误伤熔断（gobreaker 把任何非 nil error 都算失败）
		var bizErr error
		result, err := cb.Execute(func() (any, error) {
			res, cerr := p.Chat(ctx, ref.Model, req)
			if cerr != nil {
				var retryable *provider.RetryableError
				if !errors.As(cerr, &retryable) {
					bizErr = cerr
					return nil, nil
				}
				return nil, cerr
			}
			return res, nil
		})
		if bizErr != nil {
			err = bizErr
		}
		if err == nil {
			return result.(*provider.ChatResponse), ref.Provider, i > 0, nil
		}
		lastErr = err
		// 仅幂等错误（429/5xx/超时）或熔断开启时降级到下一个候选
		var retryable *provider.RetryableError
		if !errors.As(err, &retryable) && !errors.Is(err, gobreaker.ErrOpenState) {
			break
		}
	}
	return nil, "", false, fmt.Errorf("all candidates failed for %q: %w", taskType, lastErr)
}

// Embed 执行一次带路由/熔断/降级的向量化调用。
// 能力过滤：provider 未实现 Embedder 或显式关闭 supports_embeddings
// （如 DeepSeek 无 embeddings API）时跳过该候选，落到下一个支持的 provider。
func (r *Router) Embed(ctx context.Context, taskType, input string) (*provider.EmbedResponse, string, bool, error) {
	rt, ok := r.Route(taskType)
	if !ok {
		return nil, "", false, fmt.Errorf("no route for task type %q", taskType)
	}

	candidates := []ModelRef{rt.Primary, rt.Fallback}
	var lastErr error
	for i, ref := range candidates {
		p, ok := r.providers[ref.Provider]
		if !ok {
			lastErr = fmt.Errorf("provider %q not configured", ref.Provider)
			continue
		}
		if es, ok := p.(provider.EmbeddingSupporter); ok && !es.SupportsEmbedding() {
			lastErr = fmt.Errorf("provider %q does not support embeddings", ref.Provider)
			continue
		}
		emb, ok := p.(provider.Embedder)
		if !ok {
			lastErr = fmt.Errorf("provider %q has no embed capability", ref.Provider)
			continue
		}
		cb := r.breakerFor(ref.Provider)
		// 同 Chat：4xx 业务错误经 bizErr 旁路带出，不计入熔断计数
		var bizErr error
		result, err := cb.Execute(func() (any, error) {
			res, cerr := emb.Embed(ctx, ref.Model, input)
			if cerr != nil {
				var retryable *provider.RetryableError
				if !errors.As(cerr, &retryable) {
					bizErr = cerr
					return nil, nil
				}
				return nil, cerr
			}
			return res, nil
		})
		if bizErr != nil {
			err = bizErr
		}
		if err == nil {
			return result.(*provider.EmbedResponse), ref.Provider, i > 0, nil
		}
		lastErr = err
		// 仅幂等错误（429/5xx/超时）或熔断开启时降级到下一个候选
		var retryable *provider.RetryableError
		if !errors.As(err, &retryable) && !errors.Is(err, gobreaker.ErrOpenState) {
			break
		}
	}
	return nil, "", false, fmt.Errorf("all candidates failed for %q: %w", taskType, lastErr)
}
