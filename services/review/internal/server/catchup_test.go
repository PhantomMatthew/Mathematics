package server

import (
	"testing"
	"time"

	"github.com/google/uuid"
)

func TestPlanCatchUp(t *testing.T) {
	now := time.Date(2026, 10, 28, 15, 0, 0, 0, time.UTC)
	missed := make([]missedPlan, 7)
	for i := range missed {
		missed[i] = missedPlan{ID: uuid.New()}
	}

	// 今天已有 1 条负载、cap=3：今天放 2 条，次日放 3 条，后天放 2 条
	moves := planCatchUp(now, missed, []int{1, 0, 0}, 3)
	if len(moves) != 7 {
		t.Fatalf("moves = %d, want 7", len(moves))
	}
	wantDays := []int{0, 0, 1, 1, 1, 2, 2}
	for i, m := range moves {
		day := 0
		if !m.At.Equal(now) {
			day = int(m.At.Sub(now.Truncate(24*time.Hour)) / (24 * time.Hour))
		}
		if day != wantDays[i] {
			t.Fatalf("move %d day = %d, want %d", i, day, wantDays[i])
		}
	}
	if !moves[0].At.Equal(now) || !moves[2].At.Equal(time.Date(2026, 10, 29, 0, 0, 0, 0, time.UTC)) {
		t.Fatalf("slot times wrong: %v %v", moves[0].At, moves[2].At)
	}

	// 窗口放满：剩余计划不动（有界）
	moves = planCatchUp(now, missed, []int{3, 2}, 3)
	if len(moves) != 1 {
		t.Fatalf("full window moves = %d, want 1", len(moves))
	}
	if got := planCatchUp(now, missed, []int{3, 3}, 3); len(got) != 0 {
		t.Fatalf("saturated window must not move anything, got %d", len(got))
	}
}
