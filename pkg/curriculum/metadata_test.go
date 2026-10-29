package curriculum

import (
	"strings"
	"testing"
)

func TestMetadataReviewEvidenceAndDefaults(t *testing.T) {
	m := (Metadata{Version: "1.0.0-draft"}).WithDefaults("primary")
	if m.ReviewStatus != "draft" || m.GradeMin != 1 || m.GradeMax != 6 || m.CourseScope != "core" {
		t.Fatalf("draft defaults: %+v", m)
	}
	if got := Decode(nil, "junior"); got.ReviewStatus != "unreviewed" || got.GradeMin != 7 {
		t.Fatalf("legacy data cannot claim approval: %+v", got)
	}
	if got := Decode([]byte(`"invalid"`), "senior"); got.ReviewStatus != "unreviewed" || got.GradeMax != 12 {
		t.Fatalf("invalid metadata must safely fall back: %+v", got)
	}
	reviewed := Metadata{Version: "1.0.0", ReviewStatus: "reviewed", ReviewedBy: "reviewer", ReviewedAt: "2026-10-29T08:00:00Z"}
	if err := reviewed.Validate("junior"); err != nil {
		t.Fatal(err)
	}
	for _, invalid := range []Metadata{
		{Version: "1.0.0-draft", ReviewStatus: "reviewed", ReviewedBy: "reviewer", ReviewedAt: reviewed.ReviewedAt},
		{Version: "1.0.0-DRAFT ", ReviewStatus: "reviewed", ReviewedBy: "reviewer", ReviewedAt: reviewed.ReviewedAt},
		{Version: "1.0.0", ReviewStatus: "reviewed", ReviewedBy: "ai-draft-pending-teacher-review", ReviewedAt: reviewed.ReviewedAt},
		{Version: "1.0.0", ReviewStatus: "reviewed"},
		{Version: "1.0.0", ReviewStatus: "reviewed", ReviewedBy: "reviewer", ReviewedAt: "not a date"},
		{ReviewStatus: "approved"},
		{GradeMin: 6, GradeMax: 7},
		{GradeMin: 5, GradeMax: 1},
		{CourseScope: "anything"},
		{BasedOn: strings.Repeat("x", 501)},
	} {
		if err := invalid.Validate("primary"); err == nil {
			t.Errorf("accepted invalid metadata: %+v", invalid)
		}
	}
}
