package clients

import (
	"context"
	"fmt"

	"github.com/google/uuid"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
)

// KnowledgeClient 适配 knowledge-svc，实现 pipeline.KpPathfinder（生成 prompt 路径上下文）。
type KnowledgeClient struct {
	cli  knowledgev1.KnowledgeServiceClient
	auth *auth.Manager
}

func (c *KnowledgeClient) GetSubjectProfile(ctx context.Context, userID uuid.UUID, subjectID int16) (subjectprofile.Profile, error) {
	ctx = c.auth.AppendInternalCall(ctx, "practice-svc", "knowledge", userID)
	resp, err := c.cli.GetSubjectProfile(ctx, &knowledgev1.GetSubjectProfileRequest{SubjectId: int32(subjectID)})
	if err != nil {
		return subjectprofile.Profile{}, err
	}
	if resp.SubjectId != int32(subjectID) || resp.Name == "" {
		return subjectprofile.Profile{}, fmt.Errorf("invalid subject profile for %d", subjectID)
	}
	return subjectprofile.Profile{
		ID: subjectID, Name: resp.Name, Code: resp.Code, Comparison: resp.Comparison,
		GenerationInstructions: resp.GenerationInstructions, VerificationInstructions: resp.VerificationInstructions,
		GradingInstructions: resp.GradingInstructions, PartialCredit: resp.PartialCredit,
	}, nil
}

func NewKnowledgeClient(addr string, authMgr *auth.Manager) (*KnowledgeClient, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial knowledge-svc: %w", err)
	}
	return &KnowledgeClient{cli: knowledgev1.NewKnowledgeServiceClient(conn), auth: authMgr}, nil
}

// GetPath 单个知识点路径；未收录的 kp 返回空串（pipeline 按留空降级，不视为错误）。
func (c *KnowledgeClient) GetContentSnapshot(ctx context.Context, userID uuid.UUID, req *knowledgev1.GetContentSnapshotRequest) (*knowledgev1.GetContentSnapshotResponse, error) {
	ctx = c.auth.AppendInternalCall(ctx, "practice-svc", "knowledge", userID)
	return c.cli.GetContentSnapshot(ctx, req)
}

func (c *KnowledgeClient) GetPath(ctx context.Context, userID uuid.UUID, kpID int64) (string, error) {
	ctx = c.auth.AppendInternalCall(ctx, "practice-svc", "knowledge", userID)
	resp, err := c.cli.GetKpPaths(ctx, &knowledgev1.GetKpPathsRequest{Ids: []int64{kpID}})
	if err != nil {
		return "", err
	}
	return resp.Paths[kpID], nil
}
