package seed

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestK12StageGradeValidation(t *testing.T) {
	for _, tt := range []struct {
		name, stage string
		from, to    int
		wantError   string
	}{
		{"primary", "primary", 1, 6, ""},
		{"junior", "junior", 7, 9, ""},
		{"senior", "senior", 10, 12, ""},
		{"outside primary", "primary", 6, 7, "不在 primary 学段"},
		{"outside junior", "junior", 9, 10, "不在 junior 学段"},
		{"outside senior", "senior", 9, 12, "不在 senior 学段"},
		{"reversed", "primary", 5, 2, "递增的闭区间"},
		{"out of K12", "senior", 10, 13, "递增的闭区间"},
		{"unknown stage", "college", 10, 12, "stage 须为"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			dir := t.TempDir()
			meta := fmt.Sprintf("curriculum: %s-framework\nstage: %s\nname: Test\n", tt.stage, tt.stage)
			points := fmt.Sprintf(`subject: math
curriculum: %[1]s-framework
points:
  - {code: math.%[1]s.framework.1, name: Grade, level: 1}
  - {code: math.%[1]s.framework.1.1, name: Section, level: 2, parent: math.%[1]s.framework.1}
  - code: math.%[1]s.framework.1.1.1
    name: Concept
    level: 3
    parent: math.%[1]s.framework.1.1
    summary: Original concept.
    grade_range: [%[2]d, %[3]d]
`, tt.stage, tt.from, tt.to)
			for name, body := range map[string]string{"meta.yaml": meta, "kp-test.yaml": points} {
				if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0600); err != nil {
					t.Fatal(err)
				}
			}
			got, err := Validate(dir)
			if err != nil {
				t.Fatal(err)
			}
			if tt.wantError == "" {
				if len(got.Errors) != 0 {
					t.Fatalf("valid K12 curriculum rejected: %v", got.Errors)
				}
			} else if !strings.Contains(strings.Join(got.Errors, "\n"), tt.wantError) {
				t.Fatalf("want %q; got %v", tt.wantError, got.Errors)
			}
		})
	}
}
