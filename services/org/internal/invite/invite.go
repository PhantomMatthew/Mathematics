// Package invite 邀请码生成与生命周期判定（纯逻辑，DB 侧用同一判定做原子兑换）。
package invite

import (
	"crypto/rand"
	"math/big"
	"strings"
	"time"
)

// 去掉易混淆字符（0/O/1/I/L），8 位 ≈ 31^8 ≈ 8.5e11 种组合。
const alphabet = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"
const codeLen = 8

const (
	StatusActive    = "ACTIVE"
	StatusExpired   = "EXPIRED"
	StatusRevoked   = "REVOKED"
	StatusExhausted = "EXHAUSTED"
)

const (
	DefaultExpiryHours = 168  // 7 天
	MaxExpiryHours     = 2160 // 90 天
	DefaultStudentUses = 100
	DefaultTeacherUses = 10
	MaxUses            = 1000
)

// Generate 生成随机邀请码。
func Generate() (string, error) {
	max := big.NewInt(int64(len(alphabet)))
	var b strings.Builder
	for i := 0; i < codeLen; i++ {
		n, err := rand.Int(rand.Reader, max)
		if err != nil {
			return "", err
		}
		b.WriteByte(alphabet[n.Int64()])
	}
	return b.String(), nil
}

// Normalize 规整用户输入（去空白、转大写）。
func Normalize(code string) string {
	return strings.ToUpper(strings.TrimSpace(code))
}

// Code 邀请码状态快照。
type Code struct {
	ExpiresAt time.Time
	RevokedAt *time.Time
	MaxUses   int
	UseCount  int
}

// StatusAt 判定状态。撤销优先于过期优先于用尽，便于客户端给出最具体的提示。
func (c Code) StatusAt(now time.Time) string {
	switch {
	case c.RevokedAt != nil:
		return StatusRevoked
	case !now.Before(c.ExpiresAt):
		return StatusExpired
	case c.UseCount >= c.MaxUses:
		return StatusExhausted
	}
	return StatusActive
}

// Limits 把请求参数规整为实际生效值（0 取缺省，越界截断）。
func Limits(role string, maxUses, expiresInHours int) (int, time.Duration) {
	if maxUses <= 0 {
		if role == "TEACHER" {
			maxUses = DefaultTeacherUses
		} else {
			maxUses = DefaultStudentUses
		}
	}
	if maxUses > MaxUses {
		maxUses = MaxUses
	}
	if expiresInHours <= 0 {
		expiresInHours = DefaultExpiryHours
	}
	if expiresInHours > MaxExpiryHours {
		expiresInHours = MaxExpiryHours
	}
	return maxUses, time.Duration(expiresInHours) * time.Hour
}
