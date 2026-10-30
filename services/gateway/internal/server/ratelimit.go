// 接口限流（ARCHITECTURE.md 安全设计：网关层限流）。
//
// 令牌桶，两级维度：
//   - 登录类端点（POST /auth/sms-code、/auth/login、/auth/refresh，上游免鉴权）
//     按客户端 IP 走更严的认证档（防短信轰炸/撞库）；
//   - 其余请求能验签出用户身份（Bearer JWT 经 pkg/auth 验签取 sub；
//     AUTH_DEV_MODE 开发模式允许 X-User-Id 回退）按用户走通用档，否则按真实 IP 走通用档。
//
// 客户端 IP 采信 XFF 的前提是 RemoteAddr 命中可信代理（GATEWAY_TRUSTED_PROXIES，
// 缺省空 = 不信任任何 XFF），见 clientIP。
//
// 零第三方依赖：sync.Mutex + time.Now。桶表惰性过期 + 上限淘汰，防内存无限增长。
package server

import (
	"log"
	"math"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
)

// 桶表治理参数（固定值，容量/速率才走 env）。
const (
	rlMaxKeys       = 10000            // 单档桶表上限，超过触发淘汰
	rlSweepInterval = time.Minute      // 惰性清理的最小间隔
	rlIdleTTL       = 10 * time.Minute // 桶多久未访问视为过期
)

// authTierPaths 登录类端点（上游鉴权白名单），按 IP 走认证档。
var authTierPaths = map[string]bool{
	"/auth/sms-code":                true,
	"/auth/login":                   true,
	"/auth/refresh":                 true,
	"/auth/learner/login":           true,
	"/auth/learner/recovery":        true,
	"/auth/learner/handoff/preview": true,
	"/auth/learner/handoff/accept":  true,
}

// bucket 单键令牌桶。
type bucket struct {
	tokens float64
	last   time.Time // 上次结算时间（惰性 refill，也作 idle 判定）
}

// tier 一档限流器：固定速率/容量下的多键桶表。
type tier struct {
	rate  float64 // 令牌/秒
	burst float64 // 桶容量

	mu        sync.Mutex
	buckets   map[string]*bucket
	lastSweep time.Time
}

func newTier(rate, burst float64) *tier {
	return &tier{rate: rate, burst: burst, buckets: make(map[string]*bucket)}
}

// allow 取一枚令牌；被拒时返回还需等待的时长（供 Retry-After）。
func (t *tier) allow(key string, now time.Time) (bool, time.Duration) {
	t.mu.Lock()
	defer t.mu.Unlock()

	t.sweepLocked(now)

	b, ok := t.buckets[key]
	if !ok {
		if len(t.buckets) >= rlMaxKeys {
			t.evictOldestLocked()
		}
		b = &bucket{tokens: t.burst, last: now}
		t.buckets[key] = b
	}

	// 惰性 refill
	if elapsed := now.Sub(b.last).Seconds(); elapsed > 0 {
		b.tokens = math.Min(t.burst, b.tokens+elapsed*t.rate)
	}
	b.last = now

	if b.tokens >= 1 {
		b.tokens--
		return true, 0
	}
	wait := time.Duration((1 - b.tokens) / t.rate * float64(time.Second))
	return false, wait
}

// sweepLocked 惰性清理：到间隔才扫描，淘汰长时间未访问的桶。
func (t *tier) sweepLocked(now time.Time) {
	if now.Sub(t.lastSweep) < rlSweepInterval {
		return
	}
	t.lastSweep = now
	for k, b := range t.buckets {
		if now.Sub(b.last) > rlIdleTTL {
			delete(t.buckets, k)
		}
	}
}

// evictOldestLocked 表满且无过期桶可清时，淘汰最久未访问的桶（LRU 式）。
func (t *tier) evictOldestLocked() {
	var oldestKey string
	var oldest time.Time
	first := true
	for k, b := range t.buckets {
		if first || b.last.Before(oldest) {
			oldestKey, oldest, first = k, b.last, false
		}
	}
	delete(t.buckets, oldestKey)
}

// RateLimiter 双档限流器（通用档 + 认证档）。
type RateLimiter struct {
	general *tier
	auth    *tier
}

// NewRateLimiter rate/burst 单位：请求/秒、突发容量。rate<=0 视为不启用（返回 nil）。
func NewRateLimiter(rps, burst, authRPS, authBurst float64) *RateLimiter {
	if rps <= 0 || authRPS <= 0 {
		return nil
	}
	if burst < 1 {
		burst = 1
	}
	if authBurst < 1 {
		authBurst = 1
	}
	return &RateLimiter{general: newTier(rps, burst), auth: newTier(authRPS, authBurst)}
}

// rateLimiterFromEnv 读取限流配置。默认值足够宽松，devstack e2e 不会误伤：
//
//	GATEWAY_RATE_LIMIT_RPS        通用档速率（默认 20，<=0 关闭限流）
//	GATEWAY_RATE_LIMIT_BURST      通用档突发（默认 40）
//	GATEWAY_RATE_LIMIT_AUTH_RPS   认证档速率（默认 2）
//	GATEWAY_RATE_LIMIT_AUTH_BURST 认证档突发（默认 5）
func rateLimiterFromEnv() *RateLimiter {
	return NewRateLimiter(
		envFloat("GATEWAY_RATE_LIMIT_RPS", 20),
		envFloat("GATEWAY_RATE_LIMIT_BURST", 40),
		envFloat("GATEWAY_RATE_LIMIT_AUTH_RPS", 2),
		envFloat("GATEWAY_RATE_LIMIT_AUTH_BURST", 5),
	)
}

// envFloat 解析浮点环境变量；空或非法值回退默认。
func envFloat(key string, def float64) float64 {
	v := os.Getenv(key)
	if v == "" {
		return def
	}
	f, err := strconv.ParseFloat(v, 64)
	if err != nil {
		return def
	}
	return f
}

// middleware 限流中间件：登录类端点按 IP 走认证档，其余按用户（取不到则 IP）走通用档。
// 用户身份必须验签（mgr.ParseServer）；devMode 才允许 X-User-Id 键（伪造头换桶仅限本地）。
// 超限返回 429 + 统一扁平错误体（code=RATE_LIMITED）+ Retry-After（秒）。
func (rl *RateLimiter) middleware(next http.Handler, mgr *auth.Manager, devMode bool, trusted []*net.IPNet) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t := rl.general
		key := ""
		if r.Method == http.MethodPost && authTierPaths[r.URL.Path] {
			t = rl.auth
			key = "ip:" + clientIP(r, trusted)
		} else if uid, err := uploads.CallerUserID(r, mgr, devMode); err == nil && uid != "" {
			key = "u:" + uid
		} else {
			key = "ip:" + clientIP(r, trusted)
		}

		ok, wait := t.allow(key, time.Now())
		if !ok {
			secs := int(math.Ceil(wait.Seconds()))
			if secs < 1 {
				secs = 1
			}
			w.Header().Set("Retry-After", strconv.Itoa(secs))
			writeError(w, r, http.StatusTooManyRequests, "RATE_LIMITED", "请求过于频繁，请稍后重试")
			return
		}
		next.ServeHTTP(w, r)
	})
}

// trustedProxiesFromEnv 解析 GATEWAY_TRUSTED_PROXIES（逗号分隔 CIDR，支持裸 IP）。
// 缺省空 = 不信任任何 XFF。非法条目跳过并告警（不信任比信任错更安全）。
func trustedProxiesFromEnv() []*net.IPNet {
	v := os.Getenv("GATEWAY_TRUSTED_PROXIES")
	if v == "" {
		return nil
	}
	var nets []*net.IPNet
	for _, part := range strings.Split(v, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		if !strings.Contains(part, "/") {
			if ip := net.ParseIP(part); ip != nil {
				bits := 32
				if ip.To4() == nil {
					bits = 128
				}
				part = part + "/" + strconv.Itoa(bits)
			}
		}
		_, n, err := net.ParseCIDR(part)
		if err != nil {
			log.Printf("ratelimit: 忽略非法 GATEWAY_TRUSTED_PROXIES 条目 %q: %v", part, err)
			continue
		}
		nets = append(nets, n)
	}
	return nets
}

// ipNetContains 命中任一可信网段。
func ipNetContains(nets []*net.IPNet, ip net.IP) bool {
	for _, n := range nets {
		if n.Contains(ip) {
			return true
		}
	}
	return false
}

// clientIP 取客户端 IP：
//   - RemoteAddr 命中可信代理（GATEWAY_TRUSTED_PROXIES）才采信 XFF，
//     取右起第一个不可信跳——可信代理会在右侧追加真实来源，其左侧均为
//     客户端可伪造段（伪造条目只会落在已不可信的左侧，无法换桶）；
//   - 缺省无可信代理：XFF 一律忽略，用 RemoteAddr 主机部分。
func clientIP(r *http.Request, trusted []*net.IPNet) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	rip := net.ParseIP(host)
	if rip == nil || !ipNetContains(trusted, rip) {
		return host
	}
	xff := r.Header.Get("X-Forwarded-For")
	if xff == "" {
		return host
	}
	hops := strings.Split(xff, ",")
	for i := len(hops) - 1; i >= 0; i-- {
		h := strings.TrimSpace(hops[i])
		if ip := net.ParseIP(h); ip != nil && !ipNetContains(trusted, ip) {
			return h
		}
	}
	return host // XFF 全是可信跳（异常），回退 RemoteAddr
}
