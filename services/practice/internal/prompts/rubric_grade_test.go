package prompts

import "testing"

func TestParseRubricGradeResultRejectsCountMismatch(t *testing.T) {
	if _, err := ParseRubricGradeResult(`{"awarded":[true],"comment":"ok"}`, 2); err == nil {
		t.Fatal("mismatched awarded length must be rejected")
	}
	got, err := ParseRubricGradeResult(`{"awarded":[true,false],"comment":"步骤清楚"}`, 2)
	if err != nil {
		t.Fatal(err)
	}
	if len(got.Awarded) != 2 || !got.Awarded[0] || got.Awarded[1] {
		t.Fatalf("awarded = %v", got.Awarded)
	}
}
