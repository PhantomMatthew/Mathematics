// Package grading 客观题判分与验证比对用的答案归一化（纯函数）。
// 用于：① 练习客观题即时判分 ② 交叉验证时比对两个模型的答案（§9.3 第 2 层）
package grading

import (
	"strings"
	"unicode"

	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
)

// EqualFor preserves language and scientific notation outside legacy math/option answers.
func EqualFor(profile subjectprofile.Profile, a, b string, hasOptions bool) bool {
	if profile.Comparison == subjectprofile.MathComparison || (hasOptions && isOptionAnswer(a) && isOptionAnswer(b)) {
		return Equal(a, b)
	}
	return strings.TrimSpace(a) == strings.TrimSpace(b)
}

func CanAutoGrade(profile subjectprofile.Profile, answer string, optionKeys []string) bool {
	if profile.Comparison == subjectprofile.MathComparison {
		return IsObjective(answer)
	}
	if len(optionKeys) < 2 || !isOptionAnswer(answer) {
		return false
	}
	for _, key := range optionKeys {
		if isOptionAnswer(key) && Equal(answer, key) {
			return true
		}
	}
	return false
}

func isOptionAnswer(answer string) bool {
	n := Normalize(answer)
	return len(n) == 1 && n[0] >= 'a' && n[0] <= 'z'
}

// Normalize 答案归一化：
// 去首尾空白 → 全角转半角 → 忽略大小写 → 去内部空白 → 去常见前缀/标点
func Normalize(s string) string {
	s = strings.TrimSpace(s)
	s = fullwidthToHalfwidth(s)
	s = strings.ToLower(s)

	// 去常见答案前缀（"答案："、"答案:"、"answer:" 等）
	for _, prefix := range []string{"答案：", "答案:", "answer:", "answer：", "答：", "答:"} {
		if strings.HasPrefix(s, prefix) {
			s = strings.TrimSpace(s[len(prefix):])
		}
	}

	// 去所有空白字符
	s = strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) {
			return -1
		}
		return r
	}, s)

	// 去首尾标点（句号、分号等不影响判定）
	s = strings.Trim(s, "。．.；;，,")
	return s
}

// Equal 归一化后比较。选择题 "A"/"a"/"答案：A" 视为相同。
func Equal(a, b string) bool {
	return Normalize(a) == Normalize(b)
}

// IsObjective 是否客观题答案（可程序判分）：单个/多个选项字母或简短填空。
// 主观题（长文本）返回 false，走 LLM 判分。
func IsObjective(answer string) bool {
	n := Normalize(answer)
	if n == "" || len([]rune(n)) > 20 {
		return false
	}
	return true
}

// fullwidthToHalfwidth 全角 ASCII 区转半角（Ａ→A，１→1）。
func fullwidthToHalfwidth(s string) string {
	return strings.Map(func(r rune) rune {
		if r >= '！' && r <= '～' {
			return r - 0xFEE0
		}
		return r
	}, s)
}
