package server

import (
	"testing"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestFailCodeOfMapsCompetitionAndBank(t *testing.T) {
	if got := failCodeOf(status.Error(codes.PermissionDenied, "COMPETITION_DISABLED")); got != "COMPETITION_NOT_AVAILABLE" {
		t.Fatalf("competition = %s", got)
	}
	if got := failCodeOf(status.Error(codes.FailedPrecondition, "BANK_CONTENT_UNAVAILABLE")); got != "CONTENT_UNAVAILABLE" {
		t.Fatalf("bank = %s", got)
	}
	if got := failCodeOf(status.Error(codes.FailedPrecondition, "没有符合条件的错题")); got != "NO_SOURCE_MISTAKES" {
		t.Fatalf("kp = %s", got)
	}
}

func TestAssignmentTimeLimitUsesPaperDuration(t *testing.T) {
	for _, requested := range []int32{0, 3600} {
		got, err := assignmentTimeLimit("bank_paper", requested, 3600)
		if err != nil || got != 3600 {
			t.Fatalf("requested %d: got %d err=%v", requested, got, err)
		}
	}
	if _, err := assignmentTimeLimit("bank_paper", 600, 3600); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("mismatched override must be rejected: %v", err)
	}
	if _, err := assignmentTimeLimit("bank_paper", 0, 0); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("missing paper duration must be rejected: %v", err)
	}
	if got, err := assignmentTimeLimit("kp_variant", 600, 0); err != nil || got != 600 {
		t.Fatalf("kp time limit changed: got %d err=%v", got, err)
	}
}
