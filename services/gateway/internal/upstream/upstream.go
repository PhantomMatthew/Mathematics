// Package upstream 维护到后端各 gRPC 微服务的连接与 typed client，
// 并负责把入站 REST 请求的身份头透传为出站 gRPC metadata。
package upstream

import (
	"context"
	"net/http"
	"os"

	"google.golang.org/grpc"
	"google.golang.org/grpc/metadata"

	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	notificationv1 "github.com/phantommatthew/mathematics/gen/notification/v1"
	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	statsv1 "github.com/phantommatthew/mathematics/gen/stats/v1"
	userv1 "github.com/phantommatthew/mathematics/gen/user/v1"
	"github.com/phantommatthew/mathematics/pkg/grpcx"
)

// Addrs 各上游服务地址（环境变量可覆盖，缺省对齐 ARCHITECTURE 端口表）。
// llmgateway（9100）是内部服务，有意不暴露到 REST 边缘。
type Addrs struct {
	User         string // USER_SVC_ADDR，缺省 127.0.0.1:9105
	Mistake      string // MISTAKE_SVC_ADDR，缺省 127.0.0.1:9101
	Review       string // REVIEW_SVC_ADDR，缺省 127.0.0.1:9102
	Practice     string // PRACTICE_SVC_ADDR，缺省 127.0.0.1:9103
	Knowledge    string // KNOWLEDGE_SVC_ADDR，缺省 127.0.0.1:9104
	Stats        string // STATS_SVC_ADDR，缺省 127.0.0.1:9106
	Export       string // EXPORT_SVC_ADDR，缺省 127.0.0.1:9107
	Notification string // NOTIFICATION_SVC_ADDR，缺省 127.0.0.1:9108
	Org          string // ORG_SVC_ADDR，缺省 127.0.0.1:9109
}

// AddrsFromEnv 读取环境变量，未设置时回退到本地缺省端口。
func AddrsFromEnv() Addrs {
	env := func(key, def string) string {
		if v := os.Getenv(key); v != "" {
			return v
		}
		return def
	}
	return Addrs{
		User:         env("USER_SVC_ADDR", "127.0.0.1:9105"),
		Mistake:      env("MISTAKE_SVC_ADDR", "127.0.0.1:9101"),
		Review:       env("REVIEW_SVC_ADDR", "127.0.0.1:9102"),
		Practice:     env("PRACTICE_SVC_ADDR", "127.0.0.1:9103"),
		Knowledge:    env("KNOWLEDGE_SVC_ADDR", "127.0.0.1:9104"),
		Stats:        env("STATS_SVC_ADDR", "127.0.0.1:9106"),
		Export:       env("EXPORT_SVC_ADDR", "127.0.0.1:9107"),
		Notification: env("NOTIFICATION_SVC_ADDR", "127.0.0.1:9108"),
		Org:          env("ORG_SVC_ADDR", "127.0.0.1:9109"),
	}
}

// Clients 聚合各上游 typed client。grpc.NewClient 是非阻塞拨号，
// 上游未启动时调用按 gRPC 默认语义返回 Unavailable（映射为 503）。
type Clients struct {
	User         userv1.UserServiceClient
	Mistake      mistakev1.MistakeServiceClient
	Review       reviewv1.ReviewServiceClient
	Practice     practicev1.PracticeServiceClient
	Knowledge    knowledgev1.KnowledgeServiceClient
	Stats        statsv1.StatsServiceClient
	Export       exportv1.ExportServiceClient
	Notification notificationv1.NotificationServiceClient
	Org          orgv1.OrgServiceClient // 未注入时 handler 回 503

	conns []*grpc.ClientConn
}

// Dial 建立到全部上游的连接（传输凭证由 grpcx 按 GRPC_TLS_* env 决定，缺省明文）。
func Dial(addrs Addrs) (*Clients, error) {
	dial := func(addr string) (*grpc.ClientConn, error) {
		return grpcx.Dial(addr)
	}
	var err error
	c := &Clients{}
	if conn, e := dial(addrs.User); e == nil {
		c.User = userv1.NewUserServiceClient(conn)
		c.conns = append(c.conns, conn)
	} else {
		err = e
	}
	if conn, e := dial(addrs.Mistake); e == nil {
		c.Mistake = mistakev1.NewMistakeServiceClient(conn)
		c.conns = append(c.conns, conn)
	} else {
		err = e
	}
	if conn, e := dial(addrs.Review); e == nil {
		c.Review = reviewv1.NewReviewServiceClient(conn)
		c.conns = append(c.conns, conn)
	} else {
		err = e
	}
	if conn, e := dial(addrs.Practice); e == nil {
		c.Practice = practicev1.NewPracticeServiceClient(conn)
		c.conns = append(c.conns, conn)
	} else {
		err = e
	}
	if conn, e := dial(addrs.Knowledge); e == nil {
		c.Knowledge = knowledgev1.NewKnowledgeServiceClient(conn)
		c.conns = append(c.conns, conn)
	} else {
		err = e
	}
	if conn, e := dial(addrs.Stats); e == nil {
		c.Stats = statsv1.NewStatsServiceClient(conn)
		c.conns = append(c.conns, conn)
	} else {
		err = e
	}
	if conn, e := dial(addrs.Export); e == nil {
		c.Export = exportv1.NewExportServiceClient(conn)
		c.conns = append(c.conns, conn)
	} else {
		err = e
	}
	if conn, e := dial(addrs.Notification); e == nil {
		c.Notification = notificationv1.NewNotificationServiceClient(conn)
		c.conns = append(c.conns, conn)
	} else {
		err = e
	}
	if addrs.Org != "" {
		if conn, e := dial(addrs.Org); e == nil {
			c.Org = orgv1.NewOrgServiceClient(conn)
			c.conns = append(c.conns, conn)
		} else {
			err = e
		}
	}
	if err != nil {
		c.Close()
		return nil, err
	}
	return c, nil
}

// NewFromConns 直接注入已建立的连接（测试用 bufconn）。
func NewFromConns(user, mistake, review, practice, knowledge, stats, export grpc.ClientConnInterface, notification ...grpc.ClientConnInterface) *Clients {
	c := &Clients{
		User:      userv1.NewUserServiceClient(user),
		Mistake:   mistakev1.NewMistakeServiceClient(mistake),
		Review:    reviewv1.NewReviewServiceClient(review),
		Practice:  practicev1.NewPracticeServiceClient(practice),
		Knowledge: knowledgev1.NewKnowledgeServiceClient(knowledge),
		Stats:     statsv1.NewStatsServiceClient(stats),
		Export:    exportv1.NewExportServiceClient(export),
	}
	if len(notification) > 0 {
		c.Notification = notificationv1.NewNotificationServiceClient(notification[0])
	}
	return c
}

// SetOrg 注入 org-svc 连接（测试用 bufconn；NewFromConns 签名保持不变）。
func (c *Clients) SetOrg(org grpc.ClientConnInterface) { c.Org = orgv1.NewOrgServiceClient(org) }

// Close 关闭全部上游连接（NewFromConns 注入的连接不在此管理）。
func (c *Clients) Close() {
	for _, conn := range c.conns {
		_ = conn.Close()
	}
}

// Context 身份透传：入站 Authorization/X-User-Id/X-Device-Id → 出站 gRPC metadata。
//   - authorization：Bearer JWT，由上游鉴权拦截器验签（pkg/auth）
//   - x-user-id：仅 AUTH_DEV_MODE 开发模式——非 dev 模式网关已在边缘剥离该入站头
//     （server.stripIdentityHeaders），到这里的 X-User-Id 都是 dev 联调流量
//   - x-device-id：冲突诊断/设备数限制（SYNC_PROTOCOL.md §11）
func Context(r *http.Request) context.Context {
	md := metadata.New(nil)
	if v := r.Header.Get("Authorization"); v != "" {
		md.Set("authorization", v)
	}
	if v := r.Header.Get("X-User-Id"); v != "" {
		md.Set("x-user-id", v)
	}
	if v := r.Header.Get("X-Device-Id"); v != "" {
		md.Set("x-device-id", v)
	}
	return metadata.NewOutgoingContext(r.Context(), md)
}
