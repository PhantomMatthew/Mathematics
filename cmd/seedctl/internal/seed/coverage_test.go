package seed

import (
	"encoding/json"
	"testing"
)

func TestCoverageDetectsMissingGradesAndCurricula(t *testing.T) {
	ds := &Dataset{
		Coverage: &CoverageManifest{Scope: "test draft", Curricula: []CoverageRequirement{
			{Subject: "math", Curriculum: "primary-framework", GradeMin: 1, GradeMax: 2, MinConceptsPerGrade: 1},
		}},
		Curricula: []Curriculum{{Subject: "math", Code: "primary-framework", Stage: "primary", Version: "1-draft"}},
		Points:    []Point{{Subject: "math", Curriculum: "primary-framework", Code: "one", Level: 3, GradeRange: []int{1, 1}}},
	}
	report := ReportCoverage(ds)
	if len(report.Errors) != 1 || len(report.Curricula[0].MissingGrades) != 1 || report.Curricula[0].MissingGrades[0] != 2 {
		t.Fatalf("missing grade not reported: %+v", report)
	}
	ds.Points = append(ds.Points, Point{Subject: "math", Curriculum: "primary-framework", Code: "two", Level: 3, GradeRange: []int{2, 2}})
	report = ReportCoverage(ds)
	if len(report.Errors) != 0 || report.Curricula[0].ReviewStatus != "draft" {
		t.Fatalf("structural coverage must preserve draft status: %+v", report)
	}
	ds.Curricula = nil
	if len(ReportCoverage(ds).Errors) == 0 {
		t.Fatal("missing curriculum must be reported")
	}
}

func TestCurriculumMetadataChangesAreImported(t *testing.T) {
	c := Curriculum{Stage: "primary", Name: "Draft", Version: "1-draft"}
	raw, err := json.Marshal(c.metadata())
	if err != nil {
		t.Fatal(err)
	}
	db := dbCurriculum{Stage: c.Stage, Name: c.Name, Metadata: raw}
	if len(compareCurriculum(c, db)) != 0 {
		t.Fatal("matching publication metadata must be idempotent")
	}
	c.CourseScope = "mixed"
	if len(compareCurriculum(c, db)) != 1 {
		t.Fatal("metadata-only change must advance catalog")
	}
}

func TestPendingReviewMarkerCannotPublishEdges(t *testing.T) {
	pending := Edge{Source: "MANUAL", ReviewedBy: "ai-draft-pending-teacher-review"}
	if edgeReviewed(pending) {
		t.Fatal("pending-review placeholders must never approve an edge")
	}
	old := dbEdge{Source: pending.Source, ReviewedBy: pending.ReviewedBy, Reviewed: true}
	if len(compareEdge(pending, old)) != 1 {
		t.Fatal("previously published placeholder edge must be demoted on next import")
	}
}
