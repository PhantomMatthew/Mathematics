package server

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
)

func TestAnalyticsRulesTraceRecurrenceAndAssistance(t *testing.T) {
	uid := uuid.New()
	base := time.Date(2026, 3, 5, 12, 0, 0, 0, time.UTC)
	wrong := false
	correction := analyticsEvidence{ID: "correction-evidence", SourceID: uuid.NewString(), SourceKind: "attempt", Kind: "correction", MistakeID: "mistake", At: base}
	redo := analyticsEvidence{ID: "redo-evidence", SourceID: uuid.NewString(), SourceKind: "attempt", Kind: "redo", MistakeID: "mistake", At: base.Add(time.Minute), IsCorrect: &wrong}
	work := analyticsEvidence{ID: "work-evidence", SourceID: uuid.NewString(), SourceKind: "work", Kind: "work", MistakeID: "mistake", At: base, EvidenceBasis: "parent_assisted"}
	for _, tt := range []struct {
		name       string
		evidence   []analyticsEvidence
		recurrence bool
		assisted   bool
		unknown    bool
	}{
		{"false redo alone is not recurrence", []analyticsEvidence{redo}, false, false, false},
		{"correction then false redo", []analyticsEvidence{correction, redo}, true, false, false},
		{"false redo before correction", []analyticsEvidence{redo, correction}, false, false, false},
		{"assisted without check", []analyticsEvidence{work}, false, true, false},
		{"unverified check cannot clear assistance", []analyticsEvidence{work, {ID: "unknown", SourceID: "unknown", SourceKind: "check", At: base.Add(time.Hour), MistakeID: "mistake"}}, false, true, true},
		{"later objective check clears assistance", []analyticsEvidence{work, {ID: "objective", SourceID: "objective", SourceKind: "check", Eligible: true, At: base.Add(time.Hour), MistakeID: "mistake"}}, false, false, false},
		{"earlier objective check does not clear assistance", []analyticsEvidence{work, {ID: "objective", SourceKind: "check", Eligible: true, At: base.Add(-time.Hour), MistakeID: "mistake"}}, false, true, false},
	} {
		t.Run(tt.name, func(t *testing.T) {
			out := analyticsDisabled(30)
			out.Evidence = tt.evidence
			analyticsRules(uid, &out)
			codes := map[string]bool{}
			for _, r := range out.Recommendations {
				codes[r.Kind] = true
				if r.Kind == "reported_recurrence" {
					if len(r.EvidenceIDs) != 2 || r.EvidenceIDs[0] != correction.ID || r.EvidenceIDs[1] != redo.ID || r.Action.Kind != "remediation" || r.Action.ID != "mistake" {
						t.Fatalf("untraceable recurrence: %+v", r)
					}
				}
			}
			if codes["reported_recurrence"] != tt.recurrence || codes["assisted_needs_independent_check"] != tt.assisted || codes["check_eligibility_unknown"] != tt.unknown {
				t.Fatalf("wrong rules: %+v", codes)
			}
			second := analyticsDisabled(30)
			second.Evidence = tt.evidence
			analyticsRules(uid, &second)
			a, _ := json.Marshal(out)
			b, _ := json.Marshal(second)
			if string(a) != string(b) {
				t.Fatal("IDs changed for the same actual sources")
			}
		})
	}
}

func TestAnalyticsBudgetIsEvidenceBasedAndOutputBounded(t *testing.T) {
	out := analyticsDisabled(7)
	for i := 0; i < 50; i++ {
		out.Evidence = append(out.Evidence, analyticsEvidence{ID: uuid.NewString(), SourceID: uuid.NewString(), SourceKind: "work", EvidenceBasis: "reported_assisted"})
	}
	analyticsRules(uuid.New(), &out)
	if len(out.Recommendations) != 30 || !strings.Contains(strings.Join(out.Uncertainties, " "), "Recommendation limit") {
		t.Fatal("unbounded recommendations")
	}
	out = analyticsDisabled(7)
	for i := 0; i < 8; i++ {
		out.Evidence = append(out.Evidence, analyticsEvidence{ID: uuid.NewString(), SourceID: uuid.NewString(), SourceKind: "review_plan"})
	}
	analyticsRules(uuid.New(), &out)
	if len(out.Recommendations) != 2 || out.Recommendations[1].Kind != "review_budget" || len(out.Recommendations[1].EvidenceIDs) != 8 {
		t.Fatalf("missing actual review-budget evidence: %+v", out)
	}
}

func TestLearningReportCalendarWindowsIncludeDST(t *testing.T) {
	loc, err := time.LoadLocation("America/New_York")
	if err != nil {
		t.Fatal(err)
	}
	for _, tt := range []struct {
		name, now, period, start, end string
		hours                         float64
		days                          int
	}{
		{"spring week", "2026-03-09T12:00:00-04:00", "weekly", "2026-03-02T00:00:00-05:00", "2026-03-09T00:00:00-04:00", 167, 7},
		{"fall week", "2026-11-02T12:00:00-05:00", "weekly", "2026-10-26T00:00:00-04:00", "2026-11-02T00:00:00-05:00", 169, 7},
		{"February is not thirty days", "2026-03-01T12:00:00-05:00", "monthly", "2026-02-01T00:00:00-05:00", "2026-03-01T00:00:00-05:00", 672, 28},
		{"March includes DST", "2026-04-01T12:00:00-04:00", "monthly", "2026-03-01T00:00:00-05:00", "2026-04-01T00:00:00-04:00", 743, 31},
	} {
		t.Run(tt.name, func(t *testing.T) {
			now, _ := time.Parse(time.RFC3339, tt.now)
			start, end, next := learningReportWindow(now, loc, tt.period)
			if start.Format(time.RFC3339) != tt.start || end.Format(time.RFC3339) != tt.end || end.Sub(start).Hours() != tt.hours || !next.After(now) {
				t.Fatalf("bad calendar window %s %s next=%s", start, end, next)
			}
		})
	}
}
