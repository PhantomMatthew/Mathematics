package server

import (
	"log"
	"math"
	"os"
	"strconv"
)

// defaultPartialCorrectThreshold 部分分过关线：score_ratio 达到即按「答对」回灌复习调度。
const defaultPartialCorrectThreshold = 0.6

// partialCorrectThreshold 读 PARTIAL_CORRECT_THRESHOLD（(0,1]）；缺省/非法回落 0.6。
func partialCorrectThreshold() float64 {
	raw := os.Getenv("PARTIAL_CORRECT_THRESHOLD")
	if raw == "" {
		return defaultPartialCorrectThreshold
	}
	v, err := strconv.ParseFloat(raw, 64)
	if err != nil || math.IsNaN(v) || v <= 0 || v > 1 {
		log.Printf("review-svc: PARTIAL_CORRECT_THRESHOLD=%q 非法，使用默认 %v", raw, defaultPartialCorrectThreshold)
		return defaultPartialCorrectThreshold
	}
	return v
}

// passedForReview 判分结果映射为复习调度的「答对/答错」（§8.4：REMEMBERED / FORGOT）。
// 无 score_ratio（客观题、二值判分、旧事件/旧客户端）沿用 is_correct；
// 有 score_ratio 时按阈值判过关，部分分达线即算 REMEMBERED，is_correct 仅在满分时为 true。
// NaN/越界 ratio 视为无效，回落 is_correct。
func passedForReview(isCorrect bool, scoreRatio *float64) bool {
	if scoreRatio == nil || math.IsNaN(*scoreRatio) || *scoreRatio < 0 || *scoreRatio > 1 {
		return isCorrect
	}
	return isCorrect || *scoreRatio >= partialCorrectThreshold()
}
