// Package clients 跨服务客户端：mistake-svc 知识点统计（染色数据源）。
package clients

import (
	"context"
	"fmt"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/server"
)

// StatsClient 实现 server.StatsProvider：入站已鉴权用户经内部令牌代行到出站调用。
type StatsClient struct {
	cli  mistakev1.MistakeServiceClient
	auth *auth.Manager
}

func NewStatsClient(addr string, authMgr *auth.Manager) (*StatsClient, error) {
	conn, err := grpcx.Dial(addr)
	if err != nil {
		return nil, fmt.Errorf("dial mistake-svc: %w", err)
	}
	return &StatsClient{cli: mistakev1.NewMistakeServiceClient(conn), auth: authMgr}, nil
}

func (c *StatsClient) GetKpStats(ctx context.Context, subjectID int32, kpIDs []int64) (map[int64]server.KpStat, error) {
	uid, err := auth.UserIDFromContext(ctx)
	if err != nil {
		return nil, err
	}
	ctx = c.auth.AppendInternalCall(ctx, "knowledge-svc", "mistake", uid)
	resp, err := c.cli.GetKpStats(ctx, &mistakev1.GetKpStatsRequest{
		SubjectId: subjectID, KpIds: kpIDs,
	})
	if err != nil {
		return nil, err
	}
	out := make(map[int64]server.KpStat, len(resp.Stats))
	for _, st := range resp.Stats {
		out[st.KpId] = server.KpStat{
			MistakeCount:    st.MistakeCount,
			UnmasteredCount: st.UnmasteredCount,
			TotalLapses:     st.TotalLapses,
		}
	}
	return out, nil
}
