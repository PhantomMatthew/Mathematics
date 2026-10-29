package server_test

import (
	"os"
	"testing"
)

// smokeDSN 冒烟测试 DSN 获取（未配置则跳过）。
func smokeDSN(t *testing.T) string {
	t.Helper()
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	return dsn
}
