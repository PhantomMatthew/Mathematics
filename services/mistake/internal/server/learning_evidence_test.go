package server

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestEvidenceObjectiveKeepsUnverifiableAnswersSeparate(t *testing.T) {
	tests := []struct {
		name                 string
		problem              evidenceProblem
		expected, answer     string
		correct, objectively bool
	}{
		{"option correct", evidenceProblem{Options: []evidenceOption{{Key: "A"}, {Key: "B"}}}, "B", "B", true, true},
		{"option wrong", evidenceProblem{Options: []evidenceOption{{Key: "A"}, {Key: "B"}}}, "B", "A", false, true},
		{"invalid reference option", evidenceProblem{Options: []evidenceOption{{Key: "A"}}}, "B", "B", false, false},
		{"numeric equivalence", evidenceProblem{}, "1/2", "0.5", true, true},
		{"wrong numeric", evidenceProblem{}, "12", "13", false, true},
		{"text is not auto verified", evidenceProblem{}, "Polish", "polish", false, false},
		{"expression needs review", evidenceProblem{}, "2", "1+1", false, false},
		{"invalid denominator", evidenceProblem{}, "1/0", "1/0", false, false},
		{"bounded parsing", evidenceProblem{}, strings.Repeat("9", 101), "1", false, false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, objective := evidenceObjective(tt.problem, tt.expected, tt.answer)
			if got != tt.correct || objective != tt.objectively {
				t.Fatalf("got (%v,%v), want (%v,%v)", got, objective, tt.correct, tt.objectively)
			}
		})
	}
}

func TestEvidenceCheckViewProtectsAnswersAndScheduledQuestions(t *testing.T) {
	now := time.Now().UTC()
	c := evidenceCheck{ID: "test", ProblemID: "new", Kind: "delayed", Problem: evidenceProblem{StemText: "QUESTION"},
		ExpectedAnswer: "SECRET_ANSWER", Analysis: "SECRET_ANALYSIS", AvailableAt: now.Add(24 * time.Hour)}
	for _, at := range []time.Time{now, now.Add(25 * time.Hour)} {
		raw := evidenceCheckView(c, at)
		if strings.Contains(string(raw), "SECRET") || strings.Contains(string(raw), "expected_answer") {
			t.Fatalf("leaked answer before reveal: %s", raw)
		}
		var view map[string]any
		_ = json.Unmarshal(raw, &view)
		if at.Before(c.AvailableAt) && view["problem"] != nil {
			t.Fatalf("delayed question leaked early: %s", raw)
		}
	}
	c.RevealedAt = &now
	raw := evidenceCheckView(c, now.Add(25*time.Hour))
	if !strings.Contains(string(raw), "SECRET_ANSWER") || !strings.Contains(string(raw), `"answer_revealed":true`) {
		t.Fatalf("explicit reveal missing: %s", raw)
	}
}
