// Package clients 跨服务 gRPC 客户端适配。
package clients

import (
	"context"
	"encoding/json"
	"fmt"

	"github.com/google/uuid"

	llmv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
)

// LLMClient 适配 llm-gateway，实现 pipeline.LLMClient。
// llm-gateway 仅接受 internal 服务间令牌（成本敏感），调用经 AppendInternalCall
// 注入纯服务级令牌（生成/判分为后台任务，无终端用户上下文，acting_user=Nil）。
type LLMClient struct {
	cli  llmv1.LLMGatewayServiceClient
	auth *auth.Manager
}

func NewLLMClient(addr string, authMgr *auth.Manager) (*LLMClient, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial llm-gateway: %w", err)
	}
	return &LLMClient{cli: llmv1.NewLLMGatewayServiceClient(conn), auth: authMgr}, nil
}

func taskTypeOf(name string) llmv1.TaskType {
	switch name {
	case "generate_variant":
		return llmv1.TaskType_GENERATE_VARIANT
	case "verify_answer":
		return llmv1.TaskType_VERIFY_ANSWER
	case "grade_answer":
		return llmv1.TaskType_GRADE_ANSWER
	case "arbitration":
		return llmv1.TaskType_ARBITRATION
	}
	return llmv1.TaskType_TASK_TYPE_UNSPECIFIED
}

func (c *LLMClient) Chat(ctx context.Context, taskType, excludeProvider, system, user, jsonSchema string) (string, string, error) {
	ctx = c.auth.AppendInternalCall(ctx, "practice-svc", "llmgateway", uuid.Nil)
	msgs := []*llmv1.ChatMessage{{Role: "user", Content: user}}
	if system != "" {
		msgs = append([]*llmv1.ChatMessage{{Role: "system", Content: system}}, msgs...)
	}
	resp, err := c.cli.Chat(ctx, &llmv1.ChatRequest{
		TaskType:           taskTypeOf(taskType),
		Messages:           msgs,
		ResponseJsonSchema: jsonSchema,
		ExcludeProvider:    excludeProvider,
	})
	if err != nil {
		return "", "", err
	}
	return resp.Content, resp.Provider, nil
}

// Embed 题干向量化（EMBED 任务），实现 pipeline.Embedder。
// 失败由调用方降级处理（embedding 存 NULL，仅 SimHash 去重）。
func (c *LLMClient) Embed(ctx context.Context, text string) ([]float32, error) {
	ctx = c.auth.AppendInternalCall(ctx, "practice-svc", "llmgateway", uuid.Nil)
	resp, err := c.cli.Embed(ctx, &llmv1.EmbedRequest{
		TaskType: llmv1.TaskType_EMBED,
		Input:    text,
	})
	if err != nil {
		return nil, err
	}
	return resp.Embedding, nil
}

// MistakeLoader 适配 mistake-svc，实现 pipeline.MistakeLoader。
type MistakeLoader struct {
	cli  mistakev1.MistakeServiceClient
	auth *auth.Manager
}

func NewMistakeLoader(addr string, authMgr *auth.Manager) (*MistakeLoader, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial mistake-svc: %w", err)
	}
	return &MistakeLoader{cli: mistakev1.NewMistakeServiceClient(conn), auth: authMgr}, nil
}

// GetContent 服务间调用以内部令牌代行任务属主用户身份。
// 返回学科、知识点标注（生成 prompt 路径上下文用）与题目内容。
func (m *MistakeLoader) GetContent(ctx context.Context, userID, mistakeID uuid.UUID) (int16, []int64, []byte, error) {
	ctx = m.auth.AppendInternalCall(ctx, "practice-svc", "mistake", userID)
	mk, err := m.cli.GetMistake(ctx, &mistakev1.GetMistakeRequest{Id: mistakeID.String()})
	if err != nil {
		return 0, nil, nil, err
	}
	// proto ProblemContent 转回 JSONB 结构（与 DB content 同构）
	content := map[string]any{}
	if c := mk.Content; c != nil {
		content["stem_text"] = c.StemText
		content["stem_latex"] = c.StemLatex
		content["answer"] = c.Answer
		content["analysis"] = c.Analysis
	}
	raw, err := json.Marshal(content)
	return int16(mk.SubjectId), mk.KpIds, raw, err
}
