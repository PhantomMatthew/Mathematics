package server

import "testing"

func ptr(v float64) *float64 { return &v }

func TestPassedForReview(t *testing.T) {
	t.Setenv("PARTIAL_CORRECT_THRESHOLD", "")
	cases := []struct {
		name    string
		correct bool
		ratio   *float64
		want    bool
	}{
		{"legacy correct", true, nil, true},
		{"legacy wrong", false, nil, false},
		{"partial at threshold", false, ptr(0.6), true},
		{"partial below", false, ptr(0.59), false},
		{"zero", false, ptr(0), false},
		{"full", true, ptr(1), true},
		{"invalid ratio falls back", false, ptr(7), false},
	}
	for _, c := range cases {
		if got := passedForReview(c.correct, c.ratio); got != c.want {
			t.Errorf("%s: got %v want %v", c.name, got, c.want)
		}
	}
	t.Setenv("PARTIAL_CORRECT_THRESHOLD", "0.8")
	if passedForReview(false, ptr(0.7)) || !passedForReview(false, ptr(0.8)) {
		t.Error("configured threshold ignored")
	}
	for _, bad := range []string{"abc", "0", "1.5", "NaN"} {
		t.Setenv("PARTIAL_CORRECT_THRESHOLD", bad)
		if partialCorrectThreshold() != defaultPartialCorrectThreshold {
			t.Errorf("%q should fall back to default", bad)
		}
	}
}
