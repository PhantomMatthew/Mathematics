// Package reviewengine 实现间隔重复复习算法（SM-2 简化版）。
// 唯一权威规格：仓库根目录 review_algorithm_test_cases.json（spec v1.0），
// Swift / Kotlin 实现必须与本包行为一致并通过同一组用例。
// 对应文档：ARCHITECTURE.md §8。
package reviewengine

import (
	"math"
	"time"
)

type Grade string

const (
	GradeForgot     Grade = "FORGOT"
	GradeFuzzy      Grade = "FUZZY"
	GradeRemembered Grade = "REMEMBERED"
)

type Mastery string

const (
	MasteryUnmastered Mastery = "UNMASTERED"
	MasteryReviewing  Mastery = "REVIEWING"
	MasteryMastered   Mastery = "MASTERED"
)

const (
	InitialIntervalDays = 1.0
	InitialEaseFactor   = 2.5
	FuzzyFactor         = 1.2
	FuzzyCapDays        = 7.0
	ForgotIntervalDays  = 1.0
	// MasteredThreshold 连续 REMEMBERED 达到此次数后 mastery 升为 MASTERED
	MasteredThreshold = 3
)

// State 与 review_plans 表字段一一对应。
type State struct {
	IntervalDays          float64
	EaseFactor            float64
	ReviewCount           int
	LapseCount            int
	ConsecutiveRemembered int
	Mastery               Mastery
}

// Initial 首次录入时的初始状态。
func Initial() State {
	return State{
		IntervalDays: InitialIntervalDays,
		EaseFactor:   InitialEaseFactor,
		Mastery:      MasteryUnmastered,
	}
}

// roundTenth HALF_UP 保留 1 位小数（6.25 → 6.3），跨端一致的舍入规则。
func roundTenth(x float64) float64 {
	return math.Round(x*10) / 10
}

// Schedule 根据自评结果计算下一状态（纯函数，无副作用）。
// 未知 Grade（调用方漏校验的脏数据）：不计 ReviewCount、不改变任何状态，
// 原样返回——避免静默 ++ 污染复习统计。调用方（review-svc）应在 RPC 入口
// 校验 grade 枚举，此处为兜底。
func Schedule(s State, g Grade) State {
	switch g {
	case GradeRemembered:
		s.ReviewCount++
		s.IntervalDays = roundTenth(s.IntervalDays * s.EaseFactor)
		s.ConsecutiveRemembered++
		if s.ConsecutiveRemembered >= MasteredThreshold {
			s.Mastery = MasteryMastered
		} else {
			s.Mastery = MasteryReviewing
		}
	case GradeFuzzy:
		s.ReviewCount++
		s.IntervalDays = math.Min(roundTenth(s.IntervalDays*FuzzyFactor), FuzzyCapDays)
		s.ConsecutiveRemembered = 0
		// FUZZY 不改变 mastery
	case GradeForgot:
		s.ReviewCount++
		s.IntervalDays = ForgotIntervalDays
		s.LapseCount++
		s.ConsecutiveRemembered = 0
		s.Mastery = demote(s.Mastery)
	default:
		// 未知 grade：不计数、不变更（见函数注释）
		return s
	}
	return s
}

// demote FORGOT 阶梯式回退：MASTERED→REVIEWING→UNMASTERED。
func demote(m Mastery) Mastery {
	switch m {
	case MasteryMastered:
		return MasteryReviewing
	default:
		return MasteryUnmastered
	}
}

// NextReviewAt next_review_at = reviewed_at + interval_days（1 天 = 86400s）。
func NextReviewAt(s State, reviewedAt time.Time) time.Time {
	return reviewedAt.Add(time.Duration(s.IntervalDays * float64(24*time.Hour)))
}
