package seed

import (
	"strings"
	"testing"
)

func TestK12FrameworkCoverage(t *testing.T) {
	ds, err := Load("../../../../seed")
	if err != nil {
		t.Fatal(err)
	}
	expected := map[string][2]int{}
	for _, subject := range []string{"math", "chinese", "science", "politics"} {
		expected[subject+"/primary-framework"] = [2]int{1, 6}
	}
	expected["english/primary-framework"] = [2]int{3, 6}
	for _, subject := range []string{"biology", "history", "geography", "politics"} {
		expected[subject+"/junior-framework"] = [2]int{7, 9}
	}
	for _, subject := range []string{"math", "chinese", "english", "physics", "chemistry", "biology", "history", "geography", "politics"} {
		expected[subject+"/senior-framework"] = [2]int{10, 12}
	}
	for _, subject := range []string{"music", "art", "pe", "information", "labour", "inquiry"} {
		start := 1
		if subject == "information" {
			start = 3
		}
		expected[subject+"/primary-framework"] = [2]int{start, 6}
		expected[subject+"/junior-framework"] = [2]int{7, 9}
		expected[subject+"/senior-framework"] = [2]int{10, 12}
	}
	expected["technology/senior-framework"] = [2]int{10, 12}
	report := ReportCoverage(ds)
	if len(report.Errors) != 0 || len(report.Curricula) != len(ds.Curricula) {
		t.Fatalf("all course versions must declare sufficient per-grade coverage: %+v", report)
	}
	curricula := make(map[string]Curriculum)
	leafGrades := make(map[string]map[int]int)
	draftCodes := make(map[string]bool)
	for _, c := range ds.Curricula {
		curricula[c.Subject+"/"+c.Code] = c
	}
	for _, p := range ds.Points {
		key := p.Subject + "/" + p.Curriculum
		if _, ok := expected[key]; !ok {
			continue
		}
		draftCodes[p.Code] = true
		if p.Level != 3 || len(p.GradeRange) != 2 {
			continue
		}
		if leafGrades[key] == nil {
			leafGrades[key] = make(map[int]int)
		}
		for grade := p.GradeRange[0]; grade <= p.GradeRange[1]; grade++ {
			leafGrades[key][grade]++
		}
	}
	for key, grades := range expected {
		c, ok := curricula[key]
		if !ok {
			t.Errorf("missing K12 curriculum: %s", key)
			continue
		}
		if !strings.HasSuffix(c.Version, "-draft") || !strings.Contains(c.Name, "待审核") || c.Publisher != "" || c.metadata().ReviewStatus != "draft" {
			t.Errorf("%s must be clearly labeled as an unaffiliated draft: %+v", key, c)
		}
		if m := c.metadata(); m.GradeMin != grades[0] || m.GradeMax != grades[1] {
			t.Errorf("%s declared grade span does not match coverage: %+v", key, m)
		}
		for grade := grades[0]; grade <= grades[1]; grade++ {
			if leafGrades[key][grade] < 9 {
				t.Errorf("%s grade %d: want at least 9 distinct core concepts, got %d", key, grade, leafGrades[key][grade])
			}
		}
	}
	for _, edge := range ds.Edges {
		if (draftCodes[edge.From] || draftCodes[edge.To]) && edge.Source != "LLM_SUGGESTED" {
			t.Errorf("unreviewed K12 draft edge cannot claim manual approval: %s -> %s", edge.From, edge.To)
		}
	}
}
