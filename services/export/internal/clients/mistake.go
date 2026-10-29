// Package clients 跨服务客户端：mistake-svc 错题拉取（导出的数据源）。
package clients

import (
	"context"
	"fmt"

	"github.com/google/uuid"
	"google.golang.org/grpc"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
)

// listMistakesPageLimit mistake-svc ListMistakes 单页上限
// （server.go：limit<=0 或 >100 时静默重置为 20）。
const listMistakesPageLimit = 100

// mistakeLister 收窄的客户端接口，便于测试注入 fake（MistakeServiceClient 有 9 个方法）。
type mistakeLister interface {
	ListMistakes(ctx context.Context, in *mistakev1.ListMistakesRequest, opts ...grpc.CallOption) (*mistakev1.ListMistakesResponse, error)
}

// MistakeClient 从 mistake-svc 拉取用户错题。
// 与 knowledge/clients.StatsClient 不同：worker 没有入站 ctx 可透传，
// 身份由导出任务自带的 user_id 经内部令牌显式代行。
type MistakeClient struct {
	cli  mistakeLister
	auth *auth.Manager
}

func NewMistakeClient(addr string, authMgr *auth.Manager) (*MistakeClient, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial mistake-svc: %w", err)
	}
	return &MistakeClient{cli: mistakev1.NewMistakeServiceClient(conn), auth: authMgr}, nil
}

// ListMistakes keyset 游标分页拉全量：每页 limit=listMistakesPageLimit，携上一页
// PageResponse.NextCursor 续拉，直到 has_more=false；limit>0 时为累计上限（截断）。
func (c *MistakeClient) ListMistakes(ctx context.Context, userID uuid.UUID, subjectID int32, limit int32) ([]*mistakev1.Mistake, error) {
	ctx = c.auth.AppendInternalCall(ctx, "export-svc", "mistake", userID)
	var out []*mistakev1.Mistake
	var cursor string
	for {
		pageLimit := int32(listMistakesPageLimit)
		if limit > 0 && limit-int32(len(out)) < pageLimit {
			pageLimit = limit - int32(len(out))
		}
		resp, err := c.cli.ListMistakes(ctx, &mistakev1.ListMistakesRequest{
			SubjectId: subjectID,
			Page:      &commonv1.PageRequest{Cursor: cursor, Limit: pageLimit},
		})
		if err != nil {
			return nil, err
		}
		out = append(out, resp.Items...)
		page := resp.GetPage()
		if !page.GetHasMore() || page.GetNextCursor() == "" || (limit > 0 && int32(len(out)) >= limit) {
			break
		}
		cursor = page.GetNextCursor()
	}
	if limit > 0 && int32(len(out)) > limit {
		out = out[:limit]
	}
	return out, nil
}
