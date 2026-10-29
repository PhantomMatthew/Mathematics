package study

import (
	"testing"
	"time"
)

func TestBuildHonorsCapacityAndPrioritizesRecurrence(t *testing.T) {
	now := time.Date(2026, 10, 29, 21, 0, 0, 0, time.FixedZone("local", 8*3600))
	reviewed := now.AddDate(0, 0, -2)
	out, err := Build(now, "2026-10-30", 5, 5, []Candidate{
		{ID: "ordinary", LastReview: &reviewed},
		{ID: "recurrent", Recurrences: 3, LastReview: &reviewed},
		{ID: "new"},
	})
	if err != nil || len(out.Tasks) != 2 || len(out.Unscheduled) != 1 {
		t.Fatalf("capacity: %+v %v", out, err)
	}
	if out.Tasks[0].MistakeID != "recurrent" || out.Tasks[0].Date != "2026-10-29" || out.Tasks[1].Date != "2026-10-30" || len(out.Warnings) == 0 {
		t.Fatalf("ranking or dates: %+v", out)
	}
}

func TestBuildRejectsImpossibleDatesAndBudgets(t *testing.T) {
	now := time.Date(2026, 10, 29, 0, 0, 0, 0, time.UTC)
	for _, args := range []struct {
		date       string
		daily, per int
	}{
		{"2026-10-28", 10, 5}, {"2026-02-30", 10, 5},
		{"2030-10-29", 10, 5}, {"2026-10-29", 5, 6}, {"2026-10-29", 241, 5},
	} {
		if _, err := Build(now, args.date, args.daily, args.per, nil); err == nil {
			t.Errorf("accepted invalid plan: %+v", args)
		}
	}
}
