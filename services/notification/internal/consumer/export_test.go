package consumer

import "time"

// SetNow 测试注入时钟；返回恢复函数。
func SetNow(f func() time.Time) (restore func()) {
	old := nowFn
	nowFn = f
	return func() { nowFn = old }
}
