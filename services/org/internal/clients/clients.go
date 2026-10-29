// Package clients org-svc 的跨服务 gRPC 客户端适配。
// 服务间调用以内部令牌代行学生身份（auth.AppendInternalCall），与 practice-svc 对 mistake-svc 的做法一致。
package clients

import (
	"context"
	"fmt"

	"github.com/google/uuid"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
)

// Practice 以学生身份建 KP 套卷（作业派发）。
type Practice interface {
	CreateKPSet(ctx context.Context, student uuid.UUID, kpID int64, perMistake int32, timeLimitS *int32) (setID string, err error)
}

// MistakePage 错题明细一页（仅班级开关 + 学生同意后才会被调用）。
type MistakePage struct {
	Items      []*mistakev1.Mistake
	NextCursor string
	HasMore    bool
}

// Mistakes 以学生身份读取其错题列表。
type Mistakes interface {
	ListMistakes(ctx context.Context, student uuid.UUID, cursor string, limit int32) (MistakePage, error)
}

type PracticeClient struct {
	cli  practicev1.PracticeServiceClient
	auth *auth.Manager
}

func NewPracticeClient(addr string, authMgr *auth.Manager) (*PracticeClient, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial practice-svc: %w", err)
	}
	return &PracticeClient{cli: practicev1.NewPracticeServiceClient(conn), auth: authMgr}, nil
}

func (c *PracticeClient) CreateKPSet(ctx context.Context, student uuid.UUID, kpID int64, perMistake int32, timeLimitS *int32) (string, error) {
	ctx = c.auth.AppendInternalCall(ctx, "org-svc", "practice", student)
	resp, err := c.cli.CreatePracticeSet(ctx, &practicev1.CreatePracticeSetRequest{
		Source:     practicev1.PracticeSource_KP,
		KpId:       kpID,
		PerMistake: perMistake,
		TimeLimitS: timeLimitS,
	})
	if err != nil {
		return "", err
	}
	return resp.SetId, nil
}

type MistakeClient struct {
	cli  mistakev1.MistakeServiceClient
	auth *auth.Manager
}

func NewMistakeClient(addr string, authMgr *auth.Manager) (*MistakeClient, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial mistake-svc: %w", err)
	}
	return &MistakeClient{cli: mistakev1.NewMistakeServiceClient(conn), auth: authMgr}, nil
}

func (c *MistakeClient) ListMistakes(ctx context.Context, student uuid.UUID, cursor string, limit int32) (MistakePage, error) {
	ctx = c.auth.AppendInternalCall(ctx, "org-svc", "mistake", student)
	resp, err := c.cli.ListMistakes(ctx, &mistakev1.ListMistakesRequest{
		Page: &commonv1.PageRequest{Cursor: cursor, Limit: limit},
	})
	if err != nil {
		return MistakePage{}, err
	}
	p := MistakePage{Items: resp.Items}
	if resp.Page != nil {
		p.NextCursor, p.HasMore = resp.Page.NextCursor, resp.Page.HasMore
	}
	return p, nil
}
