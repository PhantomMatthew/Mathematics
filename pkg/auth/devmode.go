// 开发模式开关与服务端密钥校验（fail-closed）。
//
// 历史行为是「JWT_SECRET 为空 = 开发模式」，属于 fail-open：生产漏配密钥即静默
// 放行 x-user-id 伪造身份。现改为显式开关 AUTH_DEV_MODE=true 才允许 dev 回退；
// 非 dev 模式下密钥缺失/过短/已知 dev 值一律拒绝启动。
package auth

import (
	"errors"
	"fmt"
	"os"
)

// DevModeEnv 开发模式开关环境变量（仅 "true" 视为开启）。
const DevModeEnv = "AUTH_DEV_MODE"

// MinServerSecretLen 非 dev 模式 JWT_SECRET 最小长度（HS256 建议 ≥256 bit）。
const MinServerSecretLen = 32

// knownDevSecrets 已知开发用密钥，非 dev 模式拒绝（防 dev 值带进生产）。
var knownDevSecrets = []string{"devstack-local-secret"}

// DevModeFromEnv 读取 AUTH_DEV_MODE（仅 "true" 开启）。
func DevModeFromEnv() bool {
	return os.Getenv(DevModeEnv) == "true"
}

// NewServerManager 服务端密钥管理器构造：
//   - devMode=true：直接返回（secret 可为空，拦截器走 x-user-id 回退，本地联调/冒烟用）
//   - devMode=false：fail-closed 校验——空、长度 <MinServerSecretLen、或命中已知
//     dev 值均返回 error，调用方应 log.Fatal 拒绝启动
func NewServerManager(secret, issuer string, devMode bool) (*Manager, error) {
	if devMode {
		return NewManager(secret, issuer), nil
	}
	if secret == "" {
		return nil, errors.New("JWT_SECRET 未配置（非开发模式必须配置 ≥32 字节随机密钥；本地联调请显式设 AUTH_DEV_MODE=true）")
	}
	if len(secret) < MinServerSecretLen {
		return nil, fmt.Errorf("JWT_SECRET 长度 %d 字节，不足 %d", len(secret), MinServerSecretLen)
	}
	for _, d := range knownDevSecrets {
		if secret == d {
			return nil, errors.New("JWT_SECRET 是已知开发值，禁止用于非开发模式")
		}
	}
	return NewManager(secret, issuer), nil
}
