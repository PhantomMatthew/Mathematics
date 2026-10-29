package clients

import (
	"context"
	"fmt"

	"github.com/google/uuid"

	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
)

// ReviewClient 适配 review-svc：SMART 组卷取「到期未掌握」队列（§9.4 规则引擎数据源）。
type ReviewClient struct {
	cli  reviewv1.ReviewServiceClient
	auth *auth.Manager
}

func NewReviewClient(addr string, authMgr *auth.Manager) (*ReviewClient, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial review-svc: %w", err)
	}
	return &ReviewClient{cli: reviewv1.NewReviewServiceClient(conn), auth: authMgr}, nil
}

// DueQueue 取今日到期复习队列（含计划掌握度/遗忘次数，供 SMART 排序）。
func (c *ReviewClient) DueQueue(ctx context.Context, userID uuid.UUID, limit int32) ([]*reviewv1.TodayQueueItem, error) {
	ctx = c.auth.AppendInternalCall(ctx, "practice-svc", "review", userID)
	resp, err := c.cli.GetTodayQueue(ctx, &reviewv1.GetTodayQueueRequest{Limit: limit})
	if err != nil {
		return nil, err
	}
	return resp.Items, nil
}
