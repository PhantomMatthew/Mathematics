// Package server 实现 REST 边缘网关（openapi.yaml 30 个路径 → 后端 gRPC 转译）。
//
// 全局约定：
//   - 每请求生成 X-Request-Id（错误体 request_id 同值，贯穿排查）
//   - 接口限流：令牌桶，登录类端点按 IP 走认证档，其余按用户/IP 走通用档
//     （ratelimit.go，GATEWAY_RATE_LIMIT_* 环境变量）
//   - /sync/* 强制 X-Protocol-Version: 1（SYNC_PROTOCOL.md §10）
//   - 身份验签：网关持有 JWT_SECRET，uploads 端点与限流桶键用 pkg/auth 验签后身份；
//     非 dev 模式剥离入站 X-User-Id（AUTH_DEV_MODE=true 才保留该回退）
//   - 身份头透传给上游（upstream.Context）；/auth/sms-code、/auth/login、/auth/refresh
//     是登录类端点，上游白名单不要求 Authorization
//   - llmgateway 是内部服务，不暴露到本网关
package server

import (
	"context"
	"encoding/json"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/storage"
	"github.com/phantommatthew/mathematics/services/gateway/internal/uploads"
	"github.com/phantommatthew/mathematics/services/gateway/internal/upstream"
)

// Server REST 网关。
type Server struct {
	up            *upstream.Clients
	uploads       *uploads.Store
	s3            *storage.S3 // 非 nil = S3 模式（OBJECT_STORAGE=s3），uploads 本地盘仅作回退配置
	rl            *RateLimiter
	rlSet         bool // WithRateLimiter 显式设置过（含 nil = 关闭）
	authMgr       *auth.Manager
	devMode       bool // AUTH_DEV_MODE=true：允许 X-User-Id 回退（本地联调/冒烟）
	authSet       bool // WithAuth 显式设置过
	sessionChecks bool
	trusted       []*net.IPNet // 可信代理 CIDR（GATEWAY_TRUSTED_PROXIES），XFF 采信前提
	tpSet         bool         // WithTrustedProxies 显式设置过（含 nil = 不信任任何 XFF）
	mux           *http.ServeMux
}

// Option Server 可选依赖。
type Option func(*Server)

// WithS3 启用 S3 模式的对象存储（上传走预签名直传，读取走网关代理）。
func WithS3(s3 *storage.S3) Option {
	return func(s *Server) { s.s3 = s3 }
}

// WithRateLimiter 覆盖限流器；传 nil 显式关闭。缺省用 rateLimiterFromEnv()。
func WithRateLimiter(rl *RateLimiter) Option {
	return func(s *Server) { s.rl, s.rlSet = rl, true }
}

// WithAuth 注入验签身份（JWT Manager + devMode）。缺省从 env 推导：
// AUTH_DEV_MODE / JWT_SECRET，非 dev 模式密钥不合规直接 fatal（fail-closed）。
func WithAuth(mgr *auth.Manager, devMode bool) Option {
	return func(s *Server) { s.authMgr, s.devMode, s.authSet = mgr, devMode, true }
}

// WithTrustedProxies 设置可信代理 CIDR 列表；传 nil 显式不信任任何 XFF。
// 缺省读 GATEWAY_TRUSTED_PROXIES（逗号分隔 CIDR/裸 IP，缺省空 = 不信任）。
func WithTrustedProxies(nets []*net.IPNet) Option {
	return func(s *Server) { s.trusted, s.tpSet = nets, true }
}

// New 注册全部路由。
func New(up *upstream.Clients, store *uploads.Store, opts ...Option) *Server {
	s := &Server{up: up, uploads: store, mux: http.NewServeMux(), sessionChecks: true}
	for _, opt := range opts {
		opt(s)
	}
	if !s.rlSet {
		s.rl = rateLimiterFromEnv()
	}
	if !s.authSet {
		s.devMode = auth.DevModeFromEnv()
		mgr, err := auth.NewServerManager(os.Getenv("JWT_SECRET"), "mistake-app", s.devMode)
		if err != nil {
			log.Fatalf("gateway auth config: %v", err)
		}
		s.authMgr = mgr
	}
	if !s.tpSet {
		s.trusted = trustedProxiesFromEnv()
	}
	s.routes()
	return s
}

// Handler 中间件包装后的入口：request_id → [非 dev 剥离伪造身份头] → 限流 →
// 协议版本校验（仅 /sync/*）→ mux。
// 限流在 request_id 内侧（429 错误体要带 request_id）；桶键用验签后身份
// （ratelimit.go）；业务处理最内侧（上游另有 gRPC 鉴权拦截器二次验签）。
func (s *Server) Handler() http.Handler {
	h := s.sessionMiddleware(protocolVersionMiddleware(s.mux))
	if s.rl != nil {
		h = s.rl.middleware(h, s.authMgr, s.devMode, s.trusted)
	}
	if !s.devMode {
		// 剥离客户端可伪造的 X-User-Id，防经 upstream.Context 透传给上游
		// （上游非 dev 本就不认，此处是纵深防御 + uploads/限流不再见到伪造头）
		h = stripIdentityHeaders(h)
	}
	return requestIDMiddleware(h)
}

// stripIdentityHeaders 非 dev 模式剥离入站 X-User-Id（客户端可伪造的身份头）。
func stripIdentityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		r.Header.Del("X-User-Id")
		next.ServeHTTP(w, r)
	})
}

func (s *Server) routes() {
	s.registerNotebookRoutes()
	s.registerStudyRoutes()
	s.registerPriorityLearningRoutes()
	s.registerLearningCoordinationRoutes()
	s.registerCompetitionRoutes()
	s.registerFamilyRoutes()
	s.registerCaptureRoutes()
	// auth（登录类，上游白名单免鉴权）
	s.mux.HandleFunc("POST /auth/sms-code", s.handleSendSmsCode)
	s.mux.HandleFunc("POST /auth/login", s.handleLogin)
	s.mux.HandleFunc("POST /auth/refresh", s.handleRefresh)
	s.mux.HandleFunc("POST /auth/logout", s.handleLogout)

	// users
	s.mux.HandleFunc("GET /users/me", s.handleGetMe)
	s.mux.HandleFunc("PATCH /users/me", s.handleUpdateMe)

	// uploads（dev 对象存储，网关自实现，不调后端）
	s.mux.HandleFunc("POST /uploads/sts", s.handleUploadSTS)
	s.mux.HandleFunc("PUT /uploads/dev/{key...}", s.handleUploadPut)
	s.mux.HandleFunc("GET /uploads/dev/{key...}", s.handleUploadGet)

	// notification
	s.mux.HandleFunc("PUT /notifications/push-token", s.handleRegisterPushToken)
	s.mux.HandleFunc("DELETE /notifications/push-token", s.handleUnregisterPushToken)
	s.mux.HandleFunc("GET /notifications/preferences", s.handleGetNotificationPreferences)
	s.mux.HandleFunc("PUT /notifications/preferences", s.handleUpdateNotificationPreferences)

	// sync（网关按 scope 路由分发，SYNC_PROTOCOL.md §2）
	s.mux.HandleFunc("POST /sync/push", s.handleSyncPush)
	s.mux.HandleFunc("GET /sync/pull", s.handleSyncPull)

	// mistakes
	s.mux.HandleFunc("GET /mistakes", s.handleListMistakes)
	s.mux.HandleFunc("GET /mistakes/{id}", s.handleGetMistake)
	s.mux.HandleFunc("POST /mistakes/batch", s.handleBatchMistakes)
	s.mux.HandleFunc("PUT /mistakes/{id}/tags/{tag_id}", s.handleMistakeTag("add_tag"))
	s.mux.HandleFunc("DELETE /mistakes/{id}/tags/{tag_id}", s.handleMistakeTag("remove_tag"))
	s.mux.HandleFunc("GET /tags", s.handleListTags)
	s.mux.HandleFunc("POST /tags", s.handleCreateTag)
	s.mux.HandleFunc("PATCH /tags/{id}", s.handleUpdateTag)
	s.mux.HandleFunc("DELETE /tags/{id}", s.handleDeleteTag)
	s.mux.HandleFunc("DELETE /mistakes/{id}", s.handleDeleteMistake)
	s.mux.HandleFunc("POST /mistakes/{id}/confirm-ocr", s.handleConfirmOcr)

	// review
	s.mux.HandleFunc("GET /review/today", s.handleReviewToday)
	s.mux.HandleFunc("POST /review/logs", s.handleSubmitReviewLog)

	// practice
	s.mux.HandleFunc("POST /practice/sets", s.handleCreatePracticeSet)
	s.mux.HandleFunc("GET /practice/sets", s.handleListPracticeSets)
	s.mux.HandleFunc("GET /practice/sets/{id}", s.handleGetPracticeSet)
	s.mux.HandleFunc("POST /practice/sets/{id}/answers", s.handleSubmitAnswers)
	s.mux.HandleFunc("GET /practice/sets/{id}/result", s.handleGetPracticeResult)
	s.mux.HandleFunc("POST /practice/items/{id}/to-mistake", s.handleConvertToMistake)
	s.mux.HandleFunc("POST /practice/problems/{id}/report", s.handleReportProblem)

	// knowledge
	s.mux.HandleFunc("GET /knowledge/tree", s.handleKnowledgeTree)
	s.mux.HandleFunc("GET /knowledge/points/{id}", s.handleKnowledgePoint)
	s.mux.HandleFunc("GET /knowledge/points/{id}/lineage", s.handleKnowledgeLineage)
	s.mux.HandleFunc("GET /knowledge/points/{id}/diagnosis", s.handleKnowledgeDiagnosis)
	s.mux.HandleFunc("GET /knowledge/points/{id}/mappings", s.handleKnowledgeMappings)
	s.mux.HandleFunc("GET /knowledge/curricula", s.handleKnowledgeCurricula)
	s.mux.HandleFunc("PUT /knowledge/curricula/selection", s.handleSetCurriculumSelection)

	// stats
	s.mux.HandleFunc("GET /stats/overview", s.handleStatsOverview)
	s.mux.HandleFunc("GET /stats/weakness", s.handleStatsWeakness)
	s.mux.HandleFunc("GET /stats/trend", s.handleStatsTrend)

	// export
	s.mux.HandleFunc("POST /exports", s.handleCreateExport)
	s.mux.HandleFunc("GET /exports", s.handleListExports)
	s.mux.HandleFunc("GET /exports/{id}", s.handleGetExport)

	// org（班级/教师端；授权在 org-svc 内按成员关系 RBAC）
	s.mux.HandleFunc("POST /orgs", s.handleCreateOrg)
	s.mux.HandleFunc("GET /orgs", s.handleListMyOrgs)
	s.mux.HandleFunc("GET /orgs/{id}", s.handleGetOrg)
	s.mux.HandleFunc("PATCH /orgs/{id}", s.handleUpdateOrg)
	s.mux.HandleFunc("GET /orgs/{id}/members", s.handleListOrgMembers)
	s.mux.HandleFunc("PATCH /orgs/{id}/members/{user_id}", s.handleUpdateOrgMemberRole)
	s.mux.HandleFunc("DELETE /orgs/{id}/members/{user_id}", s.handleRemoveOrgMember)
	s.mux.HandleFunc("POST /orgs/{id}/invites", s.handleCreateOrgInvite)
	s.mux.HandleFunc("GET /orgs/{id}/invites", s.handleListOrgInvites)
	s.mux.HandleFunc("POST /orgs/{org_id}/classes", s.handleCreateClass)
	s.mux.HandleFunc("GET /orgs/{org_id}/classes", s.handleListOrgClasses)
	s.mux.HandleFunc("GET /classes", s.handleListMyClasses)
	s.mux.HandleFunc("GET /classes/{id}", s.handleGetClass)
	s.mux.HandleFunc("PATCH /classes/{id}", s.handleUpdateClass)
	s.mux.HandleFunc("DELETE /classes/{id}", s.handleArchiveClass)
	s.mux.HandleFunc("GET /classes/{id}/members", s.handleListClassMembers)
	s.mux.HandleFunc("DELETE /classes/{id}/members/{user_id}", s.handleRemoveClassMember)
	s.mux.HandleFunc("POST /classes/{id}/leave", s.handleLeaveClass)
	s.mux.HandleFunc("PUT /classes/{id}/me/consent", s.handleSetMyDetailConsent)
	s.mux.HandleFunc("POST /classes/{id}/invites", s.handleCreateClassInvite)
	s.mux.HandleFunc("GET /classes/{id}/invites", s.handleListClassInvites)
	s.mux.HandleFunc("DELETE /invites/{id}", s.handleRevokeInvite)
	s.mux.HandleFunc("GET /invites/{code}", s.handlePreviewInvite)
	s.mux.HandleFunc("POST /invites/join", s.handleJoinByInvite)
	s.mux.HandleFunc("GET /classes/{id}/stats", s.handleClassStats)
	s.mux.HandleFunc("GET /classes/{id}/members/{user_id}/mistakes", s.handleListMemberMistakes)
	s.mux.HandleFunc("POST /classes/{id}/assignments", s.handleCreateAssignment)
	s.mux.HandleFunc("GET /classes/{id}/assignments", s.handleListAssignments)
	s.mux.HandleFunc("GET /assignments/{id}", s.handleGetAssignment)
	s.mux.HandleFunc("PATCH /assignments/{id}", s.handleUpdateAssignment)
	s.mux.HandleFunc("POST /assignments/{id}/nudge", s.handleNudgeAssignment)
	s.mux.HandleFunc("POST /assignments/{id}/redispatch", s.handleRedispatchAssignment)
	s.mux.HandleFunc("POST /assignments/{id}/withdraw", s.handleWithdrawAssignment)
	s.mux.HandleFunc("GET /me/assignments", s.handleListMyAssignments)
	s.mux.HandleFunc("PUT /me/assignments/{id}/answer-share", s.handleSetAnswerShare)
	s.mux.HandleFunc("GET /assignments/{id}/students/{student_id}/answers", s.handleListAssignmentAnswers)
	s.mux.HandleFunc("POST /assignments/{id}/students/{student_id}/answers/{attempt_id}/review", s.handleReviewAssignmentAnswer)
}

// ---------- 中间件 ----------

type requestIDKey struct{}

// requestIDMiddleware 每请求生成 UUID，写 X-Request-Id 响应头并注入错误体 request_id。
func requestIDMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id := uuid.NewString()
		w.Header().Set("X-Request-Id", id)
		next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), requestIDKey{}, id)))
	})
}

func requestID(r *http.Request) string {
	if v, ok := r.Context().Value(requestIDKey{}).(string); ok {
		return v
	}
	return ""
}

// protocolVersionMiddleware 强制 /sync/* 携带 X-Protocol-Version: 1
// （SYNC_PROTOCOL.md §10：破坏性变更走版本号升级，不识别的版本拒绝服务）。
func protocolVersionMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/sync/push" || r.URL.Path == "/sync/pull" {
			if v := r.Header.Get("X-Protocol-Version"); v != "1" {
				writeError(w, r, http.StatusBadRequest, "UNSUPPORTED_PROTOCOL_VERSION",
					"X-Protocol-Version 必须为 1（SYNC_PROTOCOL.md §10）")
				return
			}
		}
		next.ServeHTTP(w, r)
	})
}

// ---------- 通用工具 ----------

// writeJSON 输出 JSON 响应体。
func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	if v != nil {
		_ = json.NewEncoder(w).Encode(v)
	}
}

// queryInt32/queryInt64/queryString 解析查询参数；非法值写 400 并返回 false。
func queryInt32(w http.ResponseWriter, r *http.Request, name string, def int32) (int32, bool) {
	raw := r.URL.Query().Get(name)
	if raw == "" {
		return def, true
	}
	n, err := strconv.ParseInt(raw, 10, 32)
	if err != nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", name+" 必须是整数")
		return 0, false
	}
	return int32(n), true
}

func queryInt64(w http.ResponseWriter, r *http.Request, name string, def int64) (int64, bool) {
	raw := r.URL.Query().Get(name)
	if raw == "" {
		return def, true
	}
	n, err := strconv.ParseInt(raw, 10, 64)
	if err != nil {
		writeError(w, r, http.StatusBadRequest, "BAD_REQUEST", name+" 必须是整数")
		return 0, false
	}
	return n, true
}
