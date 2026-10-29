// Package auth 统一鉴权：JWT 签发/校验 + gRPC 拦截器。
// 生产链路：APISIX 校验 JWT 后注入 x-user-id；服务内拦截器二次校验（纵深防御）。
// 开发模式（AUTH_DEV_MODE=true，见 devmode.go）：允许直接读取 x-user-id metadata，
// 便于本地联调与测试；空密钥不参与验签（parse 直接报错，fail-closed）。
package auth

import (
	"crypto/subtle"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/google/uuid"
)

type TokenType string

const (
	TokenAccess   TokenType = "access"
	TokenRefresh  TokenType = "refresh"
	TokenInternal TokenType = "internal" // 服务间调用（subject = "svc:"+服务名）
)

const (
	// DefaultAccessTTL access token 缺省有效期：30 分钟。残余有效窗口（注销后
	// 不可吊销）随 TTL 线性收缩；客户端 401 后经 refresh 轮换无感续期。
	DefaultAccessTTL  = 30 * time.Minute
	DefaultRefreshTTL = 30 * 24 * time.Hour
	// InternalTTL 内部令牌短有效期：每次调用现签，泄露窗口极小
	InternalTTL = 5 * time.Minute
)

// maxAccessTTL env 覆盖上限，防误配成长期令牌。
const maxAccessTTL = 24 * time.Hour

// AccessTTL 生效的 access token 有效期：JWT_ACCESS_TTL（Go duration，如 "15m"）
// 覆盖缺省；空/非法/越界（<=0 或 >24h）回退 DefaultAccessTTL。
func AccessTTL() time.Duration {
	if v := strings.TrimSpace(os.Getenv("JWT_ACCESS_TTL")); v != "" {
		if d, err := time.ParseDuration(v); err == nil && d > 0 && d <= maxAccessTTL {
			return d
		}
	}
	return DefaultAccessTTL
}

type Claims struct {
	UserID   uuid.UUID
	DeviceID uuid.UUID
	JTI      string // refresh token 轮换追踪
	Type     TokenType
	Service  string // 内部令牌的调用方服务名（Type=internal 时非空）
	Aud      string // 内部令牌的目标服务名（aud claim；接收方拦截器校验等于本服务名）
	// TenantID 租户预留（toB 化债务清单见 ARCHITECTURE.md §12）：签发/解析链路
	// 透传 tid claim，现阶段恒为空字符串、不做任何校验与隔离判定。
	TenantID string `json:"tid,omitempty"`
}

type Manager struct {
	secret []byte
	issuer string
}

func NewManager(secret, issuer string) *Manager {
	return &Manager{secret: []byte(secret), issuer: issuer}
}

type jwtClaims struct {
	DeviceID     string    `json:"device_id,omitempty"`
	ActingUserID string    `json:"acting_user_id,omitempty"` // 内部令牌代行用户
	TenantID     string    `json:"tid,omitempty"`            // 租户预留：现阶段恒空，仅透传不校验
	Type         TokenType `json:"type"`
	jwt.RegisteredClaims
}

// IssueInternal 签发服务间内部令牌：subject 标识调用方服务，aud 限定目标服务
// （接收方拦截器校验 aud 等于本服务名，防一枚被击穿的服务令牌全域冒充），
// acting_user_id 标识代行用户（uuid.Nil 表示纯服务级调用）。
// 各服务共用 JWT_SECRET，接收方拦截器按 internal 类型 + aud 双重校验。
func (m *Manager) IssueInternal(service, target string, actingUser uuid.UUID) (string, error) {
	now := time.Now()
	c := jwtClaims{
		Type: TokenInternal,
		RegisteredClaims: jwt.RegisteredClaims{
			Subject:   "svc:" + service,
			ID:        uuid.NewString(),
			Issuer:    m.issuer,
			IssuedAt:  jwt.NewNumericDate(now),
			ExpiresAt: jwt.NewNumericDate(now.Add(InternalTTL)),
		},
	}
	if target != "" {
		c.Audience = jwt.ClaimStrings{target}
	}
	if actingUser != uuid.Nil {
		c.ActingUserID = actingUser.String()
	}
	return jwt.NewWithClaims(jwt.SigningMethodHS256, c).SignedString(m.secret)
}

// Issue 签发令牌对（refresh 带独立 jti，轮换时吊销旧 jti）。
func (m *Manager) Issue(userID, deviceID uuid.UUID) (accessToken, refreshToken, jti string, err error) {
	accessToken, err = m.sign(userID, deviceID, "", TokenAccess, AccessTTL())
	if err != nil {
		return "", "", "", err
	}
	jti = uuid.NewString()
	refreshToken, err = m.sign(userID, deviceID, jti, TokenRefresh, DefaultRefreshTTL)
	if err != nil {
		return "", "", "", err
	}
	return accessToken, refreshToken, jti, nil
}

func (m *Manager) sign(userID, deviceID uuid.UUID, jti string, typ TokenType, ttl time.Duration) (string, error) {
	now := time.Now()
	claims := jwtClaims{
		DeviceID: deviceID.String(),
		Type:     typ,
		RegisteredClaims: jwt.RegisteredClaims{
			Subject:   userID.String(),
			ID:        jti,
			Issuer:    m.issuer,
			IssuedAt:  jwt.NewNumericDate(now),
			ExpiresAt: jwt.NewNumericDate(now.Add(ttl)),
		},
	}
	return jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString(m.secret)
}

// Parse 校验令牌。expectedType 防 access/refresh 混用。
func (m *Manager) Parse(tokenStr string, expectedType TokenType) (*Claims, error) {
	claims, err := m.parse(tokenStr)
	if err != nil {
		return nil, err
	}
	if subtle.ConstantTimeCompare([]byte(claims.Type), []byte(expectedType)) != 1 {
		return nil, fmt.Errorf("token type mismatch: got %s want %s", claims.Type, expectedType)
	}
	return claims, nil
}

// ParseServer 服务端入口：接受 access（终端用户）与 internal（服务间），拒绝 refresh。
func (m *Manager) ParseServer(tokenStr string) (*Claims, error) {
	claims, err := m.parse(tokenStr)
	if err != nil {
		return nil, err
	}
	if claims.Type != TokenAccess && claims.Type != TokenInternal {
		return nil, fmt.Errorf("token type %s not allowed on service endpoints", claims.Type)
	}
	return claims, nil
}

func (m *Manager) parse(tokenStr string) (*Claims, error) {
	if len(m.secret) == 0 {
		// 空密钥 HMAC 可被任意伪造 token 验过，一律拒绝（fail-closed）；
		// dev 模式无密钥时应走 x-user-id 回退而非 Bearer。
		return nil, fmt.Errorf("jwt secret 为空，拒绝验签")
	}
	token, err := jwt.ParseWithClaims(tokenStr, &jwtClaims{}, func(t *jwt.Token) (any, error) {
		if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
			return nil, fmt.Errorf("unexpected signing method: %v", t.Header["alg"])
		}
		return m.secret, nil
	}, jwt.WithIssuer(m.issuer))
	if err != nil {
		return nil, fmt.Errorf("parse token: %w", err)
	}
	claims, ok := token.Claims.(*jwtClaims)
	if !ok || !token.Valid {
		return nil, fmt.Errorf("invalid token")
	}
	if claims.Type == TokenInternal {
		// subject 是服务名不是 UUID；代行用户在 acting_user_id（可为空 = 纯服务级调用）
		uid, _ := uuid.Parse(claims.ActingUserID)
		aud := ""
		if len(claims.Audience) > 0 {
			aud = claims.Audience[0]
		}
		return &Claims{
			UserID: uid, Service: strings.TrimPrefix(claims.Subject, "svc:"),
			JTI: claims.ID, Type: claims.Type, Aud: aud, TenantID: claims.TenantID,
		}, nil
	}
	uid, err := uuid.Parse(claims.Subject)
	if err != nil {
		return nil, fmt.Errorf("invalid subject: %w", err)
	}
	did, _ := uuid.Parse(claims.DeviceID)
	return &Claims{UserID: uid, DeviceID: did, JTI: claims.ID, Type: claims.Type, TenantID: claims.TenantID}, nil
}
