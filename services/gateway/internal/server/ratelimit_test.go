package server

// 限流测试：令牌桶单元测试（速率/突发/过期清理/容量淘汰）、
// HTTP 中间件测试（429 格式与 Retry-After、放行、双档与键维度）、env 配置解析。
// 内部包测试（package server），直接用可控时钟驱动 tier.allow。

import (
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/pkg/auth"
)

// ---------- 令牌桶单元测试 ----------

func TestTierBurstAndRefill(t *testing.T) {
	tier := newTier(10, 5) // 10 tok/s，容量 5
	start := time.Date(2026, 10, 11, 12, 0, 0, 0, time.UTC)

	// 突发：容量内全部放行
	for i := 0; i < 5; i++ {
		if ok, _ := tier.allow("k", start); !ok {
			t.Fatalf("第 %d 个请求应放行（突发容量 5）", i+1)
		}
	}
	// 第 6 个立即请求被拒
	ok, wait := tier.allow("k", start)
	if ok {
		t.Fatal("突发耗尽后应拒绝")
	}
	// wait ≈ 0.1s（缺 1 令牌，速率 10/s）
	if wait < 99*time.Millisecond || wait > 101*time.Millisecond {
		t.Fatalf("wait = %v, 期望约 100ms", wait)
	}

	// 200ms 后补 2 令牌，可再放行 2 个
	later := start.Add(200 * time.Millisecond)
	for i := 0; i < 2; i++ {
		if ok, _ := tier.allow("k", later); !ok {
			t.Fatalf("refill 后第 %d 个请求应放行", i+1)
		}
	}
	if ok, _ := tier.allow("k", later); ok {
		t.Fatal("refill 的 2 个令牌耗尽后应拒绝")
	}
}

func TestTierRefillCappedAtBurst(t *testing.T) {
	tier := newTier(10, 5)
	start := time.Now()
	// 空闲 1 小时，令牌不得超容量
	if ok, _ := tier.allow("k", start); !ok {
		t.Fatal("首请求应放行")
	}
	far := start.Add(time.Hour)
	for i := 0; i < 5; i++ {
		if ok, _ := tier.allow("k", far); !ok {
			t.Fatalf("第 %d 个请求应放行", i+1)
		}
	}
	if ok, _ := tier.allow("k", far); ok {
		t.Fatal("refill 应封顶在 burst=5")
	}
}

func TestTierKeyIsolation(t *testing.T) {
	tier := newTier(1, 1)
	now := time.Now()
	if ok, _ := tier.allow("a", now); !ok {
		t.Fatal("a 首请求应放行")
	}
	if ok, _ := tier.allow("a", now); ok {
		t.Fatal("a 应被拒")
	}
	if ok, _ := tier.allow("b", now); !ok {
		t.Fatal("b 独立桶，应放行")
	}
}

func TestTierSweepExpiresIdleBuckets(t *testing.T) {
	tier := newTier(1, 1)
	start := time.Now()
	tier.allow("stale", start)

	// 推进超过清理间隔 + idleTTL，触发惰性清理
	now := start.Add(rlSweepInterval + rlIdleTTL + time.Second)
	tier.allow("probe", now)

	tier.mu.Lock()
	defer tier.mu.Unlock()
	if _, ok := tier.buckets["stale"]; ok {
		t.Fatal("闲置超过 idleTTL 的桶应被清理")
	}
	if _, ok := tier.buckets["probe"]; !ok {
		t.Fatal("活跃桶不应被清理")
	}
}

func TestTierEvictOldestWhenFull(t *testing.T) {
	tier := newTier(1, 1)
	start := time.Now()
	// 填满到上限：oldest 最早访问，其余新近访问（同一 sweep 窗口内不触发清理）
	tier.allow("oldest", start)
	for i := 0; i < rlMaxKeys-1; i++ {
		tier.allow(strconv.Itoa(i), start.Add(time.Millisecond))
	}
	// 表已满，再进新键触发淘汰
	tier.allow("newcomer", start.Add(2*time.Millisecond))

	tier.mu.Lock()
	defer tier.mu.Unlock()
	if len(tier.buckets) > rlMaxKeys {
		t.Fatalf("桶表超限: %d", len(tier.buckets))
	}
	if _, ok := tier.buckets["oldest"]; ok {
		t.Fatal("最久未访问的桶应被淘汰")
	}
	if _, ok := tier.buckets["newcomer"]; !ok {
		t.Fatal("新键应已入表")
	}
}

// ---------- HTTP 中间件测试 ----------

// devMw 开发模式中间件（X-User-Id 键可用），与冒烟测试同一形态。
func devMw(rl *RateLimiter, h http.Handler) http.Handler {
	return requestIDMiddleware(rl.middleware(h, nil, true, nil))
}

// okHandler 被限流放行时才命中。
var okHandler = http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
	w.WriteHeader(http.StatusNoContent)
})

// do 执行一个请求并返回 recorder。
func do(h http.Handler, req *http.Request) *httptest.ResponseRecorder {
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func TestMiddlewareAllowsUnderLimit(t *testing.T) {
	rl := NewRateLimiter(20, 40, 2, 5)
	h := devMw(rl, okHandler)

	req := httptest.NewRequest("GET", "/users/me", nil)
	req.Header.Set("X-User-Id", "u1")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)

	if rec.Code != http.StatusNoContent {
		t.Fatalf("未超限应放行, got %d", rec.Code)
	}
}

func TestMiddleware429BodyAndRetryAfter(t *testing.T) {
	rl := NewRateLimiter(1000, 1, 2, 5) // 通用档 burst=1，第二发必拒
	h := devMw(rl, okHandler)

	mkReq := func() *http.Request {
		req := httptest.NewRequest("GET", "/users/me", nil)
		req.Header.Set("X-User-Id", "u-burst")
		return req
	}
	if rec := do(h, mkReq()); rec.Code != http.StatusNoContent {
		t.Fatalf("首请求应放行, got %d", rec.Code)
	}

	rec := do(h, mkReq())
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("超限应 429, got %d", rec.Code)
	}
	if ra := rec.Header().Get("Retry-After"); ra != "1" {
		t.Fatalf("Retry-After = %q, 期望 \"1\"", ra)
	}
	var body errorBody
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatalf("错误体非 JSON: %v", err)
	}
	if body.Code != "RATE_LIMITED" {
		t.Fatalf("code = %q, 期望 RATE_LIMITED", body.Code)
	}
	if body.Message == "" || body.RequestID == "" {
		t.Fatalf("扁平错误体缺字段: %s", rec.Body)
	}
	// request_id 应与响应头 X-Request-Id 一致
	if body.RequestID != rec.Header().Get("X-Request-Id") {
		t.Fatal("request_id 应与 X-Request-Id 响应头一致")
	}
}

func TestMiddlewareAuthTierKeyedByIP(t *testing.T) {
	rl := NewRateLimiter(1000, 1000, 1, 1) // 认证档 1/s burst 1
	// RemoteAddr（httptest 默认 192.0.2.1）置为可信代理，XFF 才采信
	h := requestIDMiddleware(rl.middleware(okHandler, nil, false, mustCIDRs(t, "192.0.2.0/24")))

	mkReq := func(xff string) *http.Request {
		req := httptest.NewRequest("POST", "/auth/login", nil)
		req.Header.Set("X-Forwarded-For", xff)
		return req
	}
	// 采信语义 = 右起第一个不可信跳：10.0.0.1
	if rec := do(h, mkReq("203.0.113.1, 10.0.0.1")); rec.Code != http.StatusNoContent {
		t.Fatalf("首请求应放行, got %d", rec.Code)
	}
	// 同右端跳（左侧伪造段不同）仍同桶 → 拒
	if rec := do(h, mkReq("9.9.9.9, 10.0.0.1")); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("伪造 XFF 左段不应换桶, got %d", rec.Code)
	}
	// 右端跳不同 → 不同桶 → 放行
	if rec := do(h, mkReq("203.0.113.2")); rec.Code != http.StatusNoContent {
		t.Fatalf("不同 IP 应放行, got %d", rec.Code)
	}
}

func TestLearnerAuthSharesStrictIPBucket(t *testing.T) {
	for _, path := range []string{"/auth/learner/login", "/auth/learner/handoff/preview", "/auth/learner/handoff/accept"} {
		t.Run(path, func(t *testing.T) {
			rl := NewRateLimiter(1000, 1000, 1, 1)
			h := requestIDMiddleware(rl.middleware(okHandler, nil, false, nil))
			if rec := do(h, httptest.NewRequest(http.MethodPost, "/auth/login", nil)); rec.Code != http.StatusNoContent {
				t.Fatal("could not consume authentication bucket")
			}
			req := httptest.NewRequest(http.MethodPost, path, nil)
			req.Header.Set("X-User-Id", "a-different-claimed-user")
			req.Header.Set("X-Forwarded-For", "203.0.113.57")
			if rec := do(h, req); rec.Code != http.StatusTooManyRequests {
				t.Fatalf("learner authentication bypassed strict IP bucket: %d", rec.Code)
			}
		})
	}
}

// 无可信代理（缺省）：XFF 一律忽略，按 RemoteAddr 计——伪造 XFF 不能换桶。
func TestMiddlewareNoTrustedProxyIgnoresXFF(t *testing.T) {
	rl := NewRateLimiter(1000, 1000, 1, 1)
	h := requestIDMiddleware(rl.middleware(okHandler, nil, false, nil))

	mkReq := func(xff string) *http.Request {
		req := httptest.NewRequest("POST", "/auth/login", nil)
		if xff != "" {
			req.Header.Set("X-Forwarded-For", xff)
		}
		return req
	}
	if rec := do(h, mkReq("203.0.113.1")); rec.Code != http.StatusNoContent {
		t.Fatalf("首请求应放行, got %d", rec.Code)
	}
	// XFF 被忽略，仍是同一 RemoteAddr 桶 → 429
	if rec := do(h, mkReq("203.0.113.2")); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("无可信代理时 XFF 不应生效, got %d", rec.Code)
	}
}

// 用户维度桶键用验签后身份：合法 Bearer 按 sub 限流；伪造自签 token 拿不到用户桶，
// 回退真实 IP（与同 IP 匿名请求同桶）。
func TestMiddlewareUserKeyRequiresVerifiedToken(t *testing.T) {
	mgr := auth.NewManager(strings.Repeat("s", 32), "mistake-app")
	uid := uuid.New()
	tok, _, _, err := mgr.Issue(uid, uuid.New())
	if err != nil {
		t.Fatal(err)
	}

	rl := NewRateLimiter(1, 1, 1000, 1000) // 通用档 burst=1
	h := requestIDMiddleware(rl.middleware(okHandler, mgr, false, nil))

	mkReq := func(authz string) *http.Request {
		req := httptest.NewRequest("GET", "/users/me", nil)
		if authz != "" {
			req.Header.Set("Authorization", "Bearer "+authz)
		}
		return req
	}
	// 合法 token：首发放行，第二发同用户被拒
	if rec := do(h, mkReq(tok)); rec.Code != http.StatusNoContent {
		t.Fatalf("合法 token 首请求应放行, got %d", rec.Code)
	}
	if rec := do(h, mkReq(tok)); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("同用户第二发应 429, got %d", rec.Code)
	}

	// 另起限流器：伪造 token 回退 IP 桶——与同 IP 匿名请求共享配额
	rl2 := NewRateLimiter(1, 1, 1000, 1000)
	h2 := requestIDMiddleware(rl2.middleware(okHandler, mgr, false, nil))
	if rec := do(h2, mkReq("forged.bad.token")); rec.Code != http.StatusNoContent {
		t.Fatalf("伪造 token 回退 IP 桶，首发放行, got %d", rec.Code)
	}
	// 同 IP 匿名请求与伪造 token 同桶 → 429（伪造身份拿不到独立用户桶）
	if rec := do(h2, mkReq("")); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("伪造 token 不应获得独立用户桶, got %d", rec.Code)
	}
}

func TestMiddlewareGeneralTierKeyedByUser(t *testing.T) {
	rl := NewRateLimiter(1, 1, 1000, 1000)
	h := devMw(rl, okHandler)

	mkReq := func(uid string) *http.Request {
		req := httptest.NewRequest("GET", "/users/me", nil)
		if uid != "" {
			req.Header.Set("X-User-Id", uid)
		}
		return req
	}
	if rec := do(h, mkReq("u1")); rec.Code != http.StatusNoContent {
		t.Fatalf("u1 首请求应放行, got %d", rec.Code)
	}
	// 同用户即使换 IP（RemoteAddr 相同无所谓，键是用户）仍被拒
	if rec := do(h, mkReq("u1")); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("同用户应被通用档限流, got %d", rec.Code)
	}
	// 不同用户放行
	if rec := do(h, mkReq("u2")); rec.Code != http.StatusNoContent {
		t.Fatalf("不同用户应放行, got %d", rec.Code)
	}
	// 无身份 → 回退 IP 键（httptest 默认 RemoteAddr），首发放行
	if rec := do(h, mkReq("")); rec.Code != http.StatusNoContent {
		t.Fatalf("无身份请求按 IP 应放行, got %d", rec.Code)
	}
}

// ---------- env 配置解析 ----------

func TestRateLimiterFromEnv(t *testing.T) {
	t.Run("缺省值", func(t *testing.T) {
		rl := rateLimiterFromEnv()
		if rl == nil {
			t.Fatal("默认配置应启用限流")
		}
		if rl.general.rate != 20 || rl.general.burst != 40 {
			t.Fatalf("通用档 = %v/%v, 期望 20/40", rl.general.rate, rl.general.burst)
		}
		if rl.auth.rate != 2 || rl.auth.burst != 5 {
			t.Fatalf("认证档 = %v/%v, 期望 2/5", rl.auth.rate, rl.auth.burst)
		}
	})

	t.Run("自定义", func(t *testing.T) {
		t.Setenv("GATEWAY_RATE_LIMIT_RPS", "7.5")
		t.Setenv("GATEWAY_RATE_LIMIT_BURST", "15")
		t.Setenv("GATEWAY_RATE_LIMIT_AUTH_RPS", "1")
		t.Setenv("GATEWAY_RATE_LIMIT_AUTH_BURST", "3")
		rl := rateLimiterFromEnv()
		if rl.general.rate != 7.5 || rl.general.burst != 15 || rl.auth.rate != 1 || rl.auth.burst != 3 {
			t.Fatalf("env 未生效: %+v", rl)
		}
	})

	t.Run("非法值回退默认", func(t *testing.T) {
		t.Setenv("GATEWAY_RATE_LIMIT_RPS", "abc")
		rl := rateLimiterFromEnv()
		if rl == nil || rl.general.rate != 20 {
			t.Fatal("非法值应回退默认 20")
		}
	})

	t.Run("RPS<=0 关闭限流", func(t *testing.T) {
		t.Setenv("GATEWAY_RATE_LIMIT_RPS", "0")
		if rl := rateLimiterFromEnv(); rl != nil {
			t.Fatal("RPS=0 应关闭限流")
		}
	})
}

func mustCIDRs(t *testing.T, cidrs ...string) []*net.IPNet {
	t.Helper()
	var nets []*net.IPNet
	for _, c := range cidrs {
		_, n, err := net.ParseCIDR(c)
		if err != nil {
			t.Fatalf("parse cidr %q: %v", c, err)
		}
		nets = append(nets, n)
	}
	return nets
}

func TestClientIP(t *testing.T) {
	newReq := func() *http.Request {
		return httptest.NewRequest("GET", "/", nil) // RemoteAddr = 192.0.2.1:1234
	}

	// 无可信代理：XFF 一律忽略
	req := newReq()
	req.Header.Set("X-Forwarded-For", "203.0.113.9")
	if ip := clientIP(req, nil); ip != "192.0.2.1" {
		t.Fatalf("无可信代理应忽略 XFF, got %q", ip)
	}

	// RemoteAddr 命中可信代理：采信 XFF，取右起第一个不可信跳
	trusted := mustCIDRs(t, "192.0.2.0/24")
	req = newReq()
	req.Header.Set("X-Forwarded-For", "203.0.113.9, 10.1.2.3")
	if ip := clientIP(req, trusted); ip != "10.1.2.3" {
		t.Fatalf("应取右起第一个不可信跳, got %q", ip)
	}
	// 左侧伪造段不影响结果
	req.Header.Set("X-Forwarded-For", "1.1.1.1, 203.0.113.9, 10.1.2.3")
	if ip := clientIP(req, trusted); ip != "10.1.2.3" {
		t.Fatalf("伪造左段不应生效, got %q", ip)
	}
	// 右端是可信跳时跳过
	req.Header.Set("X-Forwarded-For", "  203.0.113.9 , 192.0.2.99")
	if ip := clientIP(req, trusted); ip != "203.0.113.9" {
		t.Fatalf("可信右跳应跳过（且去空白）, got %q", ip)
	}
	// 单跳
	req.Header.Set("X-Forwarded-For", "203.0.113.9")
	if ip := clientIP(req, trusted); ip != "203.0.113.9" {
		t.Fatalf("单跳 XFF, got %q", ip)
	}
	// RemoteAddr 不在可信列表：忽略 XFF
	req = newReq()
	req.RemoteAddr = "198.51.100.7:443"
	req.Header.Set("X-Forwarded-For", "203.0.113.9")
	if ip := clientIP(req, trusted); ip != "198.51.100.7" {
		t.Fatalf("不可信 RemoteAddr 应忽略 XFF, got %q", ip)
	}
	// RemoteAddr 无法解析：原样返回
	req.RemoteAddr = "garbage"
	if ip := clientIP(req, trusted); ip != "garbage" {
		t.Fatalf("RemoteAddr 无法解析时原样返回, got %q", ip)
	}
}

func TestTrustedProxiesFromEnv(t *testing.T) {
	if nets := trustedProxiesFromEnv(); nets != nil {
		t.Fatalf("缺省应为空, got %v", nets)
	}
	t.Setenv("GATEWAY_TRUSTED_PROXIES", "10.0.0.0/8, 192.168.1.10, ,bad-entry")
	nets := trustedProxiesFromEnv()
	if len(nets) != 2 {
		t.Fatalf("应解析出 2 条（非法条目跳过）, got %v", nets)
	}
	if !nets[1].Contains(net.ParseIP("192.168.1.10")) || nets[1].Contains(net.ParseIP("192.168.1.11")) {
		t.Fatalf("裸 IP 应转为 /32: %v", nets[1])
	}
}
