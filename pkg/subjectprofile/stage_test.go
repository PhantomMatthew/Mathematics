package subjectprofile

import (
	"strings"
	"testing"
)

func TestStageGuidancePreservesPolicy(t *testing.T) {
	r := Default()
	for stage, expected := range map[string]string{
		"primary": "grades 1-6",
		"junior":  "grades 7-9",
		"senior":  "grades 10-12",
	} {
		p := r.ResolveForStage(3, "小学数学", stage)
		if !strings.Contains(p.GenerationInstructions, expected) || !strings.Contains(p.GradingInstructions, expected) {
			t.Errorf("%s instructions missing stage: %+v", stage, p)
		}
		if p.Comparison != MathComparison || p.PartialCredit {
			t.Errorf("stage changed scoring policy: %+v", p)
		}
	}
	base := r.Resolve(3, "小学数学")
	if got := r.ResolveForStage(3, "小学数学", "unknown"); got != base {
		t.Fatal("unknown stage should preserve original profile")
	}
	if strings.Contains(base.GenerationInstructions, "grades") {
		t.Fatal("resolving stage must not mutate shared registry")
	}
}
