package grading

import (
	"testing"

	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
)

func TestEqualProgramOutputTrimsTrailingSpaceAndBlankLines(t *testing.T) {
	if !EqualProgramOutput("a \n b\t\n\n", "a\n b") {
		t.Fatal("trailing space and blank lines should not change the result")
	}
	if EqualProgramOutput("a\nb", "a\nc") {
		t.Fatal("different lines must not match")
	}
}

func TestCanAutoGradePart(t *testing.T) {
	profile := subjectprofile.Profile{}
	if !CanAutoGradePart("choice", profile, "A", nil) {
		t.Fatal("choice is always auto-gradable")
	}
	if !CanAutoGradePart("program_output", profile, "1\n", nil) {
		t.Fatal("program_output is always auto-gradable")
	}
	if CanAutoGradePart("proof", profile, "done", nil) {
		t.Fatal("proof is never auto-gradable")
	}
}
