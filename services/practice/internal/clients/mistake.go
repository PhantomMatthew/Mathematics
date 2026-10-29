package clients

import (
	"context"
	"fmt"

	"github.com/google/uuid"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
)

// MistakeClient 实现 server.MistakeClient：KP/SMART 组卷取错题、答错转错题闭环。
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

// withIdentity 入站已鉴权用户经内部令牌代行到出站调用。
func (c *MistakeClient) withIdentity(ctx context.Context) (context.Context, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	return c.auth.AppendInternalCall(ctx, "practice-svc", "mistake", uid), nil
}

func (c *MistakeClient) GetMistake(ctx context.Context, id uuid.UUID) (*mistakev1.Mistake, error) {
	ctx, err := c.withIdentity(ctx)
	if err != nil {
		return nil, err
	}
	return c.cli.GetMistake(ctx, &mistakev1.GetMistakeRequest{Id: id.String()})
}

func (c *MistakeClient) CreateMistake(ctx context.Context, req *mistakev1.CreateMistakeRequest) (*mistakev1.Mistake, error) {
	ctx, err := c.withIdentity(ctx)
	if err != nil {
		return nil, err
	}
	return c.cli.CreateMistake(ctx, req)
}

func (c *MistakeClient) ListMistakes(ctx context.Context, req *mistakev1.ListMistakesRequest) (*mistakev1.ListMistakesResponse, error) {
	ctx, err := c.withIdentity(ctx)
	if err != nil {
		return nil, err
	}
	return c.cli.ListMistakes(ctx, req)
}
