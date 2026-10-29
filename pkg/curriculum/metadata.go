// Package curriculum defines portable curriculum publication metadata.
package curriculum

import (
	"encoding/json"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/phantommatthew/mathematics/pkg/education"
)

type Metadata struct {
	Version      string `json:"version,omitempty" yaml:"version"`
	GradeMin     int    `json:"grade_min" yaml:"grade_min"`
	GradeMax     int    `json:"grade_max" yaml:"grade_max"`
	CourseScope  string `json:"course_scope" yaml:"course_scope"`
	ReviewStatus string `json:"review_status" yaml:"review_status"`
	BasedOn      string `json:"based_on,omitempty" yaml:"based_on"`
	ReviewedBy   string `json:"reviewed_by,omitempty" yaml:"reviewed_by"`
	ReviewedAt   string `json:"reviewed_at,omitempty" yaml:"reviewed_at"`
}

func (m Metadata) WithDefaults(stage string) Metadata {
	min, max, _ := education.GradeBounds(stage)
	if m.GradeMin == 0 {
		m.GradeMin = min
	}
	if m.GradeMax == 0 {
		m.GradeMax = max
	}
	if m.CourseScope == "" {
		m.CourseScope = "core"
	}
	if m.ReviewStatus == "" {
		m.ReviewStatus = "unreviewed"
		if strings.HasSuffix(strings.ToLower(strings.TrimSpace(m.Version)), "-draft") {
			m.ReviewStatus = "draft"
		}
	}
	return m
}

func (m Metadata) Validate(stage string) error {
	m = m.WithDefaults(stage)
	min, max, ok := education.GradeBounds(stage)
	if !ok || m.GradeMin < min || m.GradeMax > max || m.GradeMin > m.GradeMax {
		return fmt.Errorf("curriculum grades must be within its K12 stage")
	}
	switch m.CourseScope {
	case "core", "required", "elective", "mixed":
	default:
		return fmt.Errorf("course_scope must be core, required, elective or mixed")
	}
	switch m.ReviewStatus {
	case "draft", "unreviewed":
	case "reviewed":
		version, reviewer := strings.TrimSpace(m.Version), strings.TrimSpace(m.ReviewedBy)
		if strings.HasSuffix(strings.ToLower(version), "-draft") || version == "" || reviewer == "" || reviewer == "ai-draft-pending-teacher-review" {
			return fmt.Errorf("reviewed curricula require a non-draft version and reviewer")
		}
		if _, err := time.Parse(time.RFC3339, m.ReviewedAt); err != nil {
			return fmt.Errorf("reviewed curricula require an RFC3339 reviewed_at")
		}
	default:
		return fmt.Errorf("review_status must be draft, unreviewed or reviewed")
	}
	if utf8.RuneCountInString(m.Version) > 100 || utf8.RuneCountInString(m.BasedOn) > 500 || utf8.RuneCountInString(m.ReviewedBy) > 100 {
		return fmt.Errorf("curriculum version/source/reviewer exceeds length limit")
	}
	return nil
}

func Decode(raw []byte, stage string) Metadata {
	var m Metadata
	if len(raw) != 0 && json.Unmarshal(raw, &m) != nil {
		return Metadata{}.WithDefaults(stage)
	}
	m = m.WithDefaults(stage)
	if m.Validate(stage) != nil {
		return Metadata{}.WithDefaults(stage)
	}
	return m
}
