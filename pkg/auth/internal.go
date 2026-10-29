// 服务间调用的身份传递：内部令牌（HS256，共用 JWT_SECRET，5 分钟有效）。
// 替代 x-user-id 明文透传——后者任何能直连服务端口的人都可伪造用户身份。
package auth

import (
	"context"

	"github.com/google/uuid"
	"google.golang.org/grpc/metadata"
)

// AppendInternalCall 为出站服务间调用注入内部令牌（Bearer，Type=internal，aud=target）。
// caller 为调用方服务名（进 subject），target 为目标服务名（进 aud，接收方校验）。
// secret 为空（AUTH_DEV_MODE 开发模式）时回退 x-user-id，与拦截器 devMode 对齐，本地/冒烟无需配置。
func (m *Manager) AppendInternalCall(ctx context.Context, caller, target string, actingUser uuid.UUID) context.Context {
	if m == nil || len(m.secret) == 0 {
		return metadata.AppendToOutgoingContext(ctx, "x-user-id", actingUser.String())
	}
	tok, err := m.IssueInternal(caller, target, actingUser)
	if err != nil {
		return ctx // HMAC 签名不会失败；防御性回退（调用将因无凭据被拒，错误可见）
	}
	return metadata.AppendToOutgoingContext(ctx, "authorization", "Bearer "+tok)
}
