package seed

import "strings"

func edgeReviewed(e Edge) bool {
	reviewer := strings.TrimSpace(e.ReviewedBy)
	// 历史种子用 MANUAL 搭配待审占位符；它不是教师审核证明。
	return e.Source == "MANUAL" && reviewer != "" && reviewer != "ai-draft-pending-teacher-review"
}
