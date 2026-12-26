// Package server 实现 LLMGatewayService gRPC 接口。
// 计量（llm_usage_logs）走 metering 异步批量写，不阻塞调用链路（ARCHITECTURE.md §9.2）。
package server

import (
	"context"
	"fmt"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	llmv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/metering"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/provider"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/repo/sqlcdb"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/router"
)

// quotaStore 配额计数抽象（单测用 fake）。
type quotaStore interface {
	CountUserSuccessfulCallsToday(ctx context.Context, userID pgtype.UUID) (int64, error)
}

type LLMGatewayServer struct {
	llmv1.UnimplementedLLMGatewayServiceServer
	router     *router.Router
	meter      *metering.Meter
	pool       *pgxpool.Pool // nil = 计量/配额/统计降级（仅日志）
	quota      quotaStore    // nil = 不做配额检查
	dailyQuota int64         // LLM_DAILY_QUOTA，0 = 不限
}

func NewLLMGatewayServer(r *router.Router, pool *pgxpool.Pool, m *metering.Meter, dailyQuota int64) *LLMGatewayServer {
	s := &LLMGatewayServer{router: r, meter: m, pool: pool, dailyQuota: dailyQuota}
	if pool != nil {
		s.quota = sqlcdb.New(pool)
	}
	return s
}

func taskTypeName(t llmv1.TaskType) string {
	switch t {
	case llmv1.TaskType_GENERATE_VARIANT:
		return "generate_variant"
	case llmv1.TaskType_VERIFY_ANSWER:
		return "verify_answer"
	case llmv1.TaskType_TAG_KP:
		return "tag_knowledge_point"
	case llmv1.TaskType_GRADE_ANSWER:
		return "grade_answer"
	case llmv1.TaskType_SUGGEST_EDGES:
		return "suggest_edges"
	case llmv1.TaskType_ARBITRATION:
		return "arbitration"
	case llmv1.TaskType_EMBED:
		return "embed"
	case llmv1.TaskType_LEARNING_TUTOR:
		return "learning_tutor"
	case llmv1.TaskType_GENERATE_MNEMONIC:
		return "generate_mnemonic"
	default:
		return ""
	}
}

// requestUserID 从 Metadata["user_id"] 取调用方用户（llm-gateway 不直接对客户端，
// 身份由内部调用方透传）。缺失/非法时视为匿名：不查配额、计量不落 user_id。
// 匿名内部调用不计配额是有意设计：llm-gateway 由 internal 令牌闸门保护
// （auth.UnaryInternalInterceptor + RequireInternalMethods），调用方全是受信内部服务，
// 透传 user_id 是契约而非鉴权——伪造身份的终端用户令牌根本进不来。
func requestUserID(metadata map[string]string) (uuid.UUID, bool) {
	raw := metadata["user_id"]
	if raw == "" {
		return uuid.Nil, false
	}
	uid, err := uuid.Parse(raw)
	if err != nil {
		return uuid.Nil, false
	}
	return uid, true
}

// checkQuota 当日成功调用次数超 dailyQuota 时拒绝。DB 未配置时跳过（降级不限流）。
//
// 已知滞后（有意设计，勿当成 bug 修掉而不评估代价）：
// 配额计数来自 llm_usage_logs，由 metering 异步批量落库（不阻塞调用链路），
// 因此配额判断滞后于实际调用一个 flush 周期；瞬时并发也能在计数落库前穿透配额。
// 配额定位是成本护栏而非硬限流，滞后与穿透都可接受。若未来需要严格限额，
// 低成本路径是 Redis INCR + 过期键做同步计数（当前 llmgateway 无 Redis 依赖，
// 引入前需评估部署面变化）。
func (s *LLMGatewayServer) checkQuota(ctx context.Context, uid uuid.UUID) error {
	if s.dailyQuota <= 0 || s.quota == nil {
		return nil
	}
	count, err := s.quota.CountUserSuccessfulCallsToday(ctx, pgtype.UUID{Bytes: uid, Valid: true})
	if err != nil {
		// 配额计数故障不阻断主链路，只降级放行
		return nil
	}
	if count >= s.dailyQuota {
		return status.Errorf(codes.ResourceExhausted, "QUOTA_EXCEEDED: daily quota %d reached", s.dailyQuota)
	}
	return nil
}

func (s *LLMGatewayServer) Chat(ctx context.Context, req *llmv1.ChatRequest) (*llmv1.ChatResponse, error) {
	tt := taskTypeName(req.TaskType)
	if tt == "" {
		return nil, status.Error(codes.InvalidArgument, "task_type required")
	}
	if len(req.Messages) == 0 {
		return nil, status.Error(codes.InvalidArgument, "messages required")
	}
	if _, ok := s.router.SelectedRoute(tt, req.RouteId); !ok {
		return nil, status.Error(codes.InvalidArgument, "route_id is not configured for this task")
	}

	uid, hasUser := requestUserID(req.Metadata)
	if hasUser {
		if err := s.checkQuota(ctx, uid); err != nil {
			return nil, err
		}
	}

	msgs := make([]provider.Message, len(req.Messages))
	for i, m := range req.Messages {
		msgs[i] = provider.Message{Role: m.Role, Content: m.Content}
	}

	start := time.Now()
	resp, usedProvider, degraded, err := s.router.ChatRoute(ctx, tt, req.RouteId, req.ExcludeProvider, provider.ChatRequest{
		Messages:           msgs,
		Temperature:        req.Temperature,
		MaxTokens:          int(req.MaxTokens),
		ResponseJSONSchema: req.ResponseJsonSchema,
		Metadata:           req.Metadata,
	})
	if err != nil {
		s.record(metering.Entry{
			UserID: uid, HasUser: hasUser,
			TaskType: tt, Provider: usedProvider,
			LatencyMs: time.Since(start).Milliseconds(),
			Success:   false,
		})
		return nil, status.Errorf(codes.Unavailable, "llm call failed: %v", err)
	}

	// 成本估算：按 ModelInfo 单价
	cost := estimateCost(s.router, usedProvider, resp.Model, resp.Usage)

	s.record(metering.Entry{
		UserID: uid, HasUser: hasUser,
		TaskType: tt, Provider: usedProvider, Model: resp.Model,
		PromptTokens: resp.Usage.PromptTokens, OutputTokens: resp.Usage.OutputTokens,
		CostMicroUSD: cost,
		LatencyMs:    resp.Latency.Milliseconds(),
		Success:      true,
	})

	return &llmv1.ChatResponse{
		Content:      resp.Content,
		Provider:     usedProvider,
		Model:        resp.Model,
		PromptTokens: int32(resp.Usage.PromptTokens),
		OutputTokens: int32(resp.Usage.OutputTokens),
		CostMicroUsd: cost,
		LatencyMs:    resp.Latency.Milliseconds(),
		Degraded:     degraded,
	}, nil
}

// Embed 文本向量化（§9.3 第④层语义去重）。路由键固定为 "embed"，
// 只落到实现 Embedder 且未关闭 supports_embeddings 的 provider（路由层过滤）。
func (s *LLMGatewayServer) Embed(ctx context.Context, req *llmv1.EmbedRequest) (*llmv1.EmbedResponse, error) {
	if req.TaskType != llmv1.TaskType_EMBED {
		return nil, status.Error(codes.InvalidArgument, "task_type must be EMBED")
	}
	if req.Input == "" {
		return nil, status.Error(codes.InvalidArgument, "input required")
	}
	const tt = "embed"

	uid, hasUser := requestUserID(req.Metadata)
	if hasUser {
		if err := s.checkQuota(ctx, uid); err != nil {
			return nil, err
		}
	}

	start := time.Now()
	resp, usedProvider, degraded, err := s.router.Embed(ctx, tt, req.Input)
	if err != nil {
		s.record(metering.Entry{
			UserID: uid, HasUser: hasUser,
			TaskType: tt, Provider: usedProvider,
			LatencyMs: time.Since(start).Milliseconds(),
			Success:   false,
		})
		return nil, status.Errorf(codes.Unavailable, "embed call failed: %v", err)
	}

	// embedding 无 output tokens，成本只算输入侧
	cost := estimateCost(s.router, usedProvider, resp.Model, resp.Usage)

	s.record(metering.Entry{
		UserID: uid, HasUser: hasUser,
		TaskType: tt, Provider: usedProvider, Model: resp.Model,
		PromptTokens: resp.Usage.PromptTokens,
		CostMicroUSD: cost,
		LatencyMs:    resp.Latency.Milliseconds(),
		Success:      true,
	})

	return &llmv1.EmbedResponse{
		Embedding:    resp.Embedding,
		Provider:     usedProvider,
		Model:        resp.Model,
		PromptTokens: int32(resp.Usage.PromptTokens),
		CostMicroUsd: cost,
		LatencyMs:    resp.Latency.Milliseconds(),
		Degraded:     degraded,
	}, nil
}

func (s *LLMGatewayServer) record(e metering.Entry) {
	if s.meter != nil {
		s.meter.Record(e)
	}
}

// estimateCost 按 provider.Models() 单价（微美元/千 token）计算成本。
// 整数运算避免浮点误差：(prompt*input + output*output) / 1000，四舍五入到微美元。
// 未知 provider/model 返回 0（不阻断调用）。
func estimateCost(r *router.Router, providerName, model string, u provider.Usage) int64 {
	m, ok := r.ModelPrice(providerName, model)
	if !ok {
		return 0
	}
	num := int64(u.PromptTokens)*m.InputPriceMicroPer1K + int64(u.OutputTokens)*m.OutputPriceMicroPer1K
	return (num + 500) / 1000
}

func (s *LLMGatewayServer) ListRoutes(_ context.Context, _ *llmv1.ListRoutesRequest) (*llmv1.ListRoutesResponse, error) {
	snap := s.router.Snapshot()
	resp := &llmv1.ListRoutesResponse{Routes: make([]*llmv1.RouteInfo, 0, len(snap))}
	for _, rs := range snap {
		info := &llmv1.RouteInfo{
			TaskType: rs.TaskType,
			Label:    rs.Label,
			Primary:  modelRefName(rs.Primary),
			// 熔断状态以 primary 为准（fallback 打开时路由已整体不可用）
			CircuitOpen: rs.PrimaryCircuit == "open",
		}
		for _, option := range rs.Alternatives {
			info.Alternatives = append(info.Alternatives, &llmv1.RouteOption{
				RouteId: option.RouteID, Label: option.Label,
				Primary: modelRefName(option.Primary), Fallback: modelRefName(option.Fallback),
			})
		}
		if rs.Fallback.Provider != "" {
			info.Fallback = modelRefName(rs.Fallback)
		}
		resp.Routes = append(resp.Routes, info)
	}
	return resp, nil
}

func modelRefName(ref router.ModelRef) string {
	if ref.Provider == "" {
		return ""
	}
	return ref.Provider + "/" + ref.Model
}

func (s *LLMGatewayServer) GetUsageStats(ctx context.Context, req *llmv1.GetUsageStatsRequest) (*llmv1.GetUsageStatsResponse, error) {
	if s.pool == nil {
		return nil, status.Error(codes.Unavailable, "usage stats unavailable: database not configured")
	}
	to := time.Now()
	if req.To != nil {
		to = req.To.AsTime()
	}
	from := to.Add(-24 * time.Hour)
	if req.From != nil {
		from = req.From.AsTime()
	}
	if !from.Before(to) {
		return nil, status.Error(codes.InvalidArgument, "from must be before to")
	}

	q := sqlcdb.New(s.pool)
	resp := &llmv1.GetUsageStatsResponse{}
	add := func(key string, calls, prompt, output, cost int64, rate float64) {
		resp.Buckets = append(resp.Buckets, &llmv1.UsageBucket{
			Key: key, Calls: calls, PromptTokens: prompt, OutputTokens: output,
			CostMicroUsd: cost, SuccessRate: rate,
		})
	}

	switch req.GroupBy {
	case "", "provider":
		rows, err := q.UsageStatsByProvider(ctx, sqlcdb.UsageStatsByProviderParams{CreatedAt: from, CreatedAt_2: to})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "usage stats: %v", err)
		}
		for _, r := range rows {
			add(r.Key, r.Calls, r.PromptTokens, r.OutputTokens, r.CostMicroUsd, r.SuccessRate)
		}
	case "model":
		rows, err := q.UsageStatsByModel(ctx, sqlcdb.UsageStatsByModelParams{CreatedAt: from, CreatedAt_2: to})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "usage stats: %v", err)
		}
		for _, r := range rows {
			add(r.Key, r.Calls, r.PromptTokens, r.OutputTokens, r.CostMicroUsd, r.SuccessRate)
		}
	case "task_type":
		rows, err := q.UsageStatsByTaskType(ctx, sqlcdb.UsageStatsByTaskTypeParams{CreatedAt: from, CreatedAt_2: to})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "usage stats: %v", err)
		}
		for _, r := range rows {
			add(r.Key, r.Calls, r.PromptTokens, r.OutputTokens, r.CostMicroUsd, r.SuccessRate)
		}
	default:
		return nil, status.Error(codes.InvalidArgument, fmt.Sprintf("group_by must be one of provider|model|task_type, got %q", req.GroupBy))
	}
	return resp, nil
}
