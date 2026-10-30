package auth

import (
	"context"
	"log"
	"os"
	"strings"

	"github.com/google/uuid"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

type claimsKey struct{}

// ContextWithClaims 注入已验证身份（拦截器、跨服务转发与测试共用）。
func ContextWithClaims(ctx context.Context, c *Claims) context.Context {
	return context.WithValue(ctx, claimsKey{}, c)
}

// publicMethods 无需鉴权的方法前缀（登录/注册）。
var publicPrefixes = []string{
	"/user.v1.UserService/SendSmsCode",
	"/user.v1.UserService/Login",
	"/user.v1.UserService/RefreshToken",
}

// UnaryInterceptor 鉴权拦截器：
//   - 白名单方法直接放行
//   - 生产：校验 Authorization Bearer JWT（access 终端用户 / internal 服务间），claims 注入 ctx；
//     internal 令牌另校验 aud 等于本服务名（serviceName，空则读 SERVICE_NAME env），防越服务冒充
//   - devMode（仅 AUTH_DEV_MODE=true 时由调用方开启，见 devmode.go）：
//     回退读取 x-user-id metadata（本地联调/冒烟测试用，生产必须关闭）；
//     aud 不匹配/缺失也仅记日志放行（与 dev 回退对齐）
func UnaryInterceptor(m *Manager, devMode bool, serviceName string) grpc.UnaryServerInterceptor {
	return func(ctx context.Context, req any, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (any, error) {
		if info.FullMethod == "/user.v1.UserService/LearnerAuth" {
			return handler(ctx, req)
		}
		for _, p := range publicPrefixes {
			if strings.HasPrefix(info.FullMethod, p) {
				return handler(ctx, req)
			}
		}

		md, _ := metadata.FromIncomingContext(ctx)
		if auth := md.Get("authorization"); len(auth) > 0 && m != nil {
			tokenStr := strings.TrimPrefix(auth[0], "Bearer ")
			claims, err := m.ParseServer(tokenStr)
			if err != nil {
				return nil, status.Error(codes.Unauthenticated, "TOKEN_EXPIRED or invalid: "+err.Error())
			}
			if err := checkInternalAudience(claims, serviceName, devMode); err != nil {
				return nil, err
			}
			return handler(ContextWithClaims(ctx, claims), req)
		}

		if devMode {
			// 开发回退：x-user-id metadata（冒烟测试与本地联调用，生产必须关闭）
			if vals := md.Get("x-user-id"); len(vals) > 0 {
				if uid, err := uuid.Parse(vals[0]); err == nil {
					return handler(ContextWithClaims(ctx, &Claims{UserID: uid}), req)
				}
			}
		}
		return nil, status.Error(codes.Unauthenticated, "missing credentials")
	}
}

// checkInternalAudience internal 令牌的 aud 约束：aud 必须等于本服务名
// （任一服务被击穿时其令牌不能冒充其他服务）。access 令牌无 aud 约束。
// devMode 下不匹配/缺失仅记日志放行（本地联调对齐 dev 回退语义）。
func checkInternalAudience(claims *Claims, serviceName string, devMode bool) error {
	if claims.Type != TokenInternal {
		return nil
	}
	if serviceName == "" {
		serviceName = os.Getenv("SERVICE_NAME")
	}
	if claims.Aud != "" && serviceName != "" && claims.Aud == serviceName {
		return nil
	}
	if devMode {
		log.Printf("auth: internal 令牌 aud=%q 与本服务名 %q 不匹配（dev 模式放行，生产将拒绝）", claims.Aud, serviceName)
		return nil
	}
	return status.Error(codes.Unauthenticated, "internal token audience mismatch")
}

// UnaryInternalInterceptor 服务间专用鉴权：仅接受 Type=internal 令牌
// （ParseServer 同时放行 access，本拦截器再收紧一档——llm-gateway 等成本敏感
// 内部服务不应被终端用户 token 直接调用），且 aud 必须等于本服务名
// （serviceName，空则读 SERVICE_NAME env）。devMode 回退 x-user-id 与
// UnaryInterceptor 对齐（本地联调/冒烟用，生产必须关闭）。
func UnaryInternalInterceptor(m *Manager, devMode bool, serviceName string) grpc.UnaryServerInterceptor {
	return func(ctx context.Context, req any, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (any, error) {
		md, _ := metadata.FromIncomingContext(ctx)
		if authz := md.Get("authorization"); len(authz) > 0 && m != nil {
			tokenStr := strings.TrimPrefix(authz[0], "Bearer ")
			claims, err := m.parse(tokenStr)
			if err != nil {
				return nil, status.Error(codes.Unauthenticated, "TOKEN_EXPIRED or invalid: "+err.Error())
			}
			if claims.Type != TokenInternal {
				return nil, status.Error(codes.Unauthenticated, "internal token required")
			}
			if err := checkInternalAudience(claims, serviceName, devMode); err != nil {
				return nil, err
			}
			return handler(ContextWithClaims(ctx, claims), req)
		}
		if devMode {
			if vals := md.Get("x-user-id"); len(vals) > 0 {
				if uid, err := uuid.Parse(vals[0]); err == nil {
					return handler(ContextWithClaims(ctx, &Claims{UserID: uid}), req)
				}
			}
		}
		return nil, status.Error(codes.Unauthenticated, "missing credentials")
	}
}

// RequireInternalMethods 方法级 internal-only 闸门：列出的方法仅接受
// Type=internal 令牌（SendPush 等补偿通道——终端用户 access token 可伪造
// target user 骚扰/欺骗推送）。须排在 UnaryInterceptor 之后（claims 已注入）。
// devMode 下 x-user-id 回退产生的无类型 claims 放行（与 UnaryInterceptor 对齐）。
func RequireInternalMethods(devMode bool, methods ...string) grpc.UnaryServerInterceptor {
	set := make(map[string]bool, len(methods))
	for _, m := range methods {
		set[m] = true
	}
	return func(ctx context.Context, req any, info *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (any, error) {
		if !set[info.FullMethod] {
			return handler(ctx, req)
		}
		claims, ok := ClaimsFromContext(ctx)
		if !ok || claims == nil {
			return nil, status.Error(codes.Unauthenticated, "missing authenticated identity")
		}
		if claims.Type == TokenInternal {
			return handler(ctx, req)
		}
		if devMode && claims.Type == "" {
			return handler(ctx, req) // dev x-user-id 回退
		}
		return nil, status.Error(codes.PermissionDenied, "internal service token required")
	}
}

// UserIDFromContext 取已鉴权用户。各服务 handler 统一改用此函数。
func UserIDFromContext(ctx context.Context) (uuid.UUID, error) {
	claims, ok := ctx.Value(claimsKey{}).(*Claims)
	if !ok || claims == nil {
		return uuid.Nil, status.Error(codes.Unauthenticated, "missing authenticated user")
	}
	return claims.UserID, nil
}

// ClaimsFromContext 供需要 device_id / jti 的场景。
func ClaimsFromContext(ctx context.Context) (*Claims, bool) {
	claims, ok := ctx.Value(claimsKey{}).(*Claims)
	return claims, ok && claims != nil
}
