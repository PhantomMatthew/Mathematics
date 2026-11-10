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
