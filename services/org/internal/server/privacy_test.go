package server

import (
	"testing"
	"time"
)

func TestRoundCount(t *testing.T) {
	cases := []struct{ n, step, want int }{
		{0, 5, 0}, {1, 5, 0}, {2, 5, 0}, {3, 5, 5}, {7, 5, 5}, {8, 5, 10}, {12, 5, 10}, {13, 5, 15},
		{7, 1, 7}, {7, 0, 7}, {-1, 5, -1},
	}
	for _, c := range cases {
		if got := roundCount(c.n, c.step); got != c.want {
			t.Errorf("roundCount(%d,%d)=%d want %d", c.n, c.step, got, c.want)
		}
	}
}

func TestShouldRound(t *testing.T) {
	if !shouldRound(29, 30, 5) || shouldRound(30, 30, 5) || shouldRound(10, 30, 1) || shouldRound(10, 0, 5) {
		t.Fatal("shouldRound boundary wrong")
	}
}

func TestTenureCutoffAndCooldown(t *testing.T) {
	now := time.Date(2025, 1, 10, 12, 0, 0, 0, time.UTC)
	if got := tenureCutoff(now, 7); !got.Equal(now.AddDate(0, 0, -7)) {
		t.Fatalf("cutoff=%v", got)
	}
	if got := tenureCutoff(now, 0); !got.Equal(now) {
		t.Fatalf("days=0 must not gate: %v", got)
	}
	if rem := cooldownRemaining(now.Add(-24*time.Hour), now, 7); rem != 6*24*time.Hour {
		t.Fatalf("rem=%v", rem)
	}
	if rem := cooldownRemaining(now.AddDate(0, 0, -8), now, 7); rem > 0 {
		t.Fatalf("expired cooldown must be <=0: %v", rem)
	}
	if rem := cooldownRemaining(now, now, 0); rem != 0 {
		t.Fatalf("disabled cooldown: %v", rem)
	}
}

func TestSnapshotFresh(t *testing.T) {
	now := time.Now()
	if !snapshotFresh(now.Add(-time.Hour), now, 24*time.Hour) || snapshotFresh(now.Add(-25*time.Hour), now, 24*time.Hour) || snapshotFresh(now.Add(time.Hour), now, 24*time.Hour) {
		t.Fatal("snapshotFresh wrong")
	}
}
