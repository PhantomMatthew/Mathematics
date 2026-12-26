// Package knowledgeclient 从 knowledge-svc 拉取竞赛标签词表，供错题侧镜像成系统标签。
package knowledgeclient

import (
	"context"
	"fmt"
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc"
	"google.golang.org/protobuf/types/known/timestamppb"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
)

// Client 以 mistake-svc 身份调用 knowledge-svc。镜像不代表某个用户。
type Client struct {
	cli  knowledgev1.KnowledgeServiceClient
	auth *auth.Manager
	conn *grpc.ClientConn
}

func New(addr string, authMgr *auth.Manager) (*Client, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial knowledge-svc: %w", err)
	}
	return &Client{cli: knowledgev1.NewKnowledgeServiceClient(conn), auth: authMgr, conn: conn}, nil
}

func (c *Client) Close() error {
	if c == nil || c.conn == nil {
		return nil
	}
	return c.conn.Close()
}

func (c *Client) MnemonicContext(ctx context.Context, kpID int64) (*knowledgev1.MnemonicContext, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	ctx = c.auth.AppendInternalCall(ctx, "mistake-svc", "knowledge", uid)
	return c.cli.GetMnemonicContext(ctx, &knowledgev1.GetMnemonicContextRequest{Id: kpID})
}

func userID(ctx context.Context) (uuid.UUID, error) {
	return auth.UserIDFromContext(ctx)
}

func (c *Client) MirrorCompetitionTags(ctx context.Context, after time.Time, afterID, limit int32) (*knowledgev1.MirrorCompetitionTagsResponse, error) {
	ctx = c.auth.AppendInternalCall(ctx, "mistake-svc", "knowledge", uuid.Nil)
	req := &knowledgev1.MirrorCompetitionTagsRequest{AfterId: afterID, Limit: limit}
	if !after.IsZero() {
		req.AfterUpdatedAt = timestamppb.New(after)
	}
	return c.cli.MirrorCompetitionTags(ctx, req)
}
