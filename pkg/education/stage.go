// Package education defines the supported K12 curriculum stages.
package education

const (
	Primary = "primary"
	Junior  = "junior"
	Senior  = "senior"
)

func GradeBounds(stage string) (int, int, bool) {
	switch stage {
	case Primary:
		return 1, 6, true
	case Junior:
		return 7, 9, true
	case Senior:
		return 10, 12, true
	default:
		return 0, 0, false
	}
}

func ValidStage(stage string) bool {
	_, _, ok := GradeBounds(stage)
	return ok
}

func StageForGrade(grade int) string {
	switch {
	case grade >= 1 && grade <= 6:
		return Primary
	case grade >= 7 && grade <= 9:
		return Junior
	case grade >= 10 && grade <= 12:
		return Senior
	default:
		return ""
	}
}
