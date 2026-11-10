// Package competition defines competition tracks, the controlled competition tag
// vocabulary, mistake provenance and the deployment-level access gate.
package competition

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/pkg/education"
)

const (
	FacetContest = "contest"
	FacetTopic   = "topic"

	TagTypePrefix    = "COMP_"
	EnabledStagesEnv = "COMPETITION_ENABLED_STAGES"

	ReasonDisabled      = "COMPETITION_DISABLED"
	ReasonStageDisabled = "COMPETITION_STAGE_DISABLED"

	MaxLevels            = 12
	MaxProvenanceBytes   = 4096
	maxLevelCodeLength   = 30
	maxLevelNameRunes    = 50
	maxTagCodeLength     = 60
	maxMetadataTextRunes = 100
	maxBasedOnRunes      = 500
)

var (
	levelCodeRegexp = regexp.MustCompile(`^[a-z0-9-]+$`)
	tagCodeRegexp   = regexp.MustCompile(`^(contest|topic)\.[a-z0-9]+\.[a-z0-9-]+$`)
)

// Level is one competition level of a track (for example a league round).
type Level struct {
	Code      string   `json:"code" yaml:"code"`
	Name      string   `json:"name" yaml:"name"`
	SortOrder int      `json:"sort_order" yaml:"sort_order"`
	Stages    []string `json:"stages" yaml:"stages"`
}

func ValidateLevels(levels []Level) error {
	if len(levels) == 0 || len(levels) > MaxLevels {
		return fmt.Errorf("a track needs 1-%d levels", MaxLevels)
	}
	seen := map[string]bool{}
	for _, level := range levels {
		if len(level.Code) > maxLevelCodeLength || !levelCodeRegexp.MatchString(level.Code) {
			return fmt.Errorf("level code %q must match %s and be at most %d characters", level.Code, levelCodeRegexp, maxLevelCodeLength)
		}
		if seen[level.Code] {
			return fmt.Errorf("duplicate level code %q", level.Code)
		}
		seen[level.Code] = true
		name := strings.TrimSpace(level.Name)
		if name == "" || !utf8.ValidString(level.Name) || utf8.RuneCountInString(level.Name) > maxLevelNameRunes {
			return fmt.Errorf("level %q needs a name of at most %d characters", level.Code, maxLevelNameRunes)
		}
		if !ValidStages(level.Stages) {
			return fmt.Errorf("level %q needs 1-3 distinct stages among primary/junior/senior", level.Code)
		}
	}
	return nil
}

func FindLevel(levels []Level, code string) (Level, bool) {
	for _, level := range levels {
		if level.Code == code {
			return level, true
		}
	}
	return Level{}, false
}

// TrackMetadata mirrors curriculum review metadata without grade or course scope.
type TrackMetadata struct {
	Version      string `json:"version,omitempty" yaml:"version"`
	ReviewStatus string `json:"review_status" yaml:"review_status"`
	BasedOn      string `json:"based_on,omitempty" yaml:"based_on"`
	ReviewedBy   string `json:"reviewed_by,omitempty" yaml:"reviewed_by"`
	ReviewedAt   string `json:"reviewed_at,omitempty" yaml:"reviewed_at"`
}

func (m TrackMetadata) WithDefaults() TrackMetadata {
	if m.ReviewStatus == "" {
		m.ReviewStatus = "unreviewed"
		if strings.HasSuffix(strings.ToLower(strings.TrimSpace(m.Version)), "-draft") {
			m.ReviewStatus = "draft"
		}
	}
	return m
}

func (m TrackMetadata) Validate() error {
	m = m.WithDefaults()
	switch m.ReviewStatus {
	case "draft", "unreviewed":
	case "reviewed":
		version, reviewer := strings.TrimSpace(m.Version), strings.TrimSpace(m.ReviewedBy)
		if strings.HasSuffix(strings.ToLower(version), "-draft") || version == "" || reviewer == "" || reviewer == "ai-draft-pending-teacher-review" {
			return fmt.Errorf("reviewed tracks require a non-draft version and reviewer")
		}
		if _, err := time.Parse(time.RFC3339, m.ReviewedAt); err != nil {
			return fmt.Errorf("reviewed tracks require an RFC3339 reviewed_at")
		}
	default:
		return fmt.Errorf("review_status must be draft, unreviewed or reviewed")
	}
	if utf8.RuneCountInString(m.Version) > maxMetadataTextRunes || utf8.RuneCountInString(m.BasedOn) > maxBasedOnRunes || utf8.RuneCountInString(m.ReviewedBy) > maxMetadataTextRunes {
		return fmt.Errorf("track version/source/reviewer exceeds length limit")
	}
	return nil
}

// DecodeTrackMetadata never lets malformed stored metadata claim a review.
func DecodeTrackMetadata(raw []byte) TrackMetadata {
	var m TrackMetadata
	if len(raw) != 0 && json.Unmarshal(raw, &m) != nil {
		return TrackMetadata{}.WithDefaults()
	}
	m = m.WithDefaults()
	if m.Validate() != nil {
		return TrackMetadata{}.WithDefaults()
	}
	return m
}

func ValidStages(stages []string) bool {
	if len(stages) == 0 || len(stages) > 3 {
		return false
	}
	seen := map[string]bool{}
	for _, stage := range stages {
		if !education.ValidStage(stage) || seen[stage] {
			return false
		}
		seen[stage] = true
	}
	return true
}

func ValidFacet(facet string) bool {
	return facet == FacetContest || facet == FacetTopic
}

// ValidTagCode requires the code prefix to equal the facet.
func ValidTagCode(code, facet string) bool {
	return ValidFacet(facet) && len(code) <= maxTagCodeLength && tagCodeRegexp.MatchString(code) &&
		strings.HasPrefix(code, facet+".")
}

// TagType is the mistake-side system tag type for a mirrored competition tag.
func TagType(facet string, subjectID int16) string {
	switch facet {
	case FacetContest:
		return fmt.Sprintf("%sCONTEST:%d", TagTypePrefix, subjectID)
	case FacetTopic:
		return fmt.Sprintf("%sTOPIC:%d", TagTypePrefix, subjectID)
	default:
		return ""
	}
}

// IsReservedTagType reports types that only the vocabulary mirror may write.
func IsReservedTagType(t string) bool {
	return strings.HasPrefix(strings.ToUpper(strings.TrimSpace(t)), TagTypePrefix)
}

// EnabledStages reads COMPETITION_ENABLED_STAGES. Empty or malformed
// configuration disables competition features entirely.
func EnabledStages() map[string]bool {
	result := map[string]bool{}
	raw := strings.TrimSpace(os.Getenv(EnabledStagesEnv))
	if raw == "" {
		return result
	}
	for _, part := range strings.Split(raw, ",") {
		stage := strings.TrimSpace(part)
		if !education.ValidStage(stage) {
			return map[string]bool{}
		}
		result[stage] = true
	}
	return result
}

// AccessAllowed gates learners by their declared grade. Users without a grade
// may browse whenever at least one stage is enabled.
func AccessAllowed(enabled map[string]bool, grade *int16) (bool, string) {
	if len(enabled) == 0 {
		return false, ReasonDisabled
	}
	if grade == nil {
		return true, ""
	}
	stage := education.StageForGrade(int(*grade))
	if stage == "" || !enabled[stage] {
		return false, ReasonStageDisabled
	}
	return true, ""
}

// MistakeProvenance records where a mistake recorded from the bank came from.
type MistakeProvenance struct {
	BankContentID string `json:"bank_content_id,omitempty"`
	BankRevision  int    `json:"bank_revision,omitempty"`
	PartLabel     string `json:"part_label,omitempty"`
	ContestCode   string `json:"contest_code,omitempty"`
	Year          int    `json:"year,omitempty"`
	Round         string `json:"round,omitempty"`
	ProblemNumber string `json:"problem_number,omitempty"`
	SourceTitle   string `json:"source_title,omitempty"`
}

func DecodeMistakeProvenance(raw []byte) (*MistakeProvenance, error) {
	if len(raw) == 0 || len(raw) > MaxProvenanceBytes {
		return nil, fmt.Errorf("provenance must be a JSON object of at most %d bytes", MaxProvenanceBytes)
	}
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.DisallowUnknownFields()
	var p MistakeProvenance
	if err := decoder.Decode(&p); err != nil {
		return nil, fmt.Errorf("provenance must be a JSON object with known fields")
	}
	if _, err := decoder.Token(); err != io.EOF {
		return nil, fmt.Errorf("provenance must contain a single JSON object")
	}
	if bytes.HasPrefix(bytes.TrimSpace(raw), []byte("null")) {
		return nil, fmt.Errorf("provenance must be a JSON object")
	}
	if p.BankContentID != "" {
		if _, err := uuid.Parse(p.BankContentID); err != nil || p.BankRevision <= 0 {
			return nil, fmt.Errorf("bank_content_id must be a UUID with a positive bank_revision")
		}
	} else if p.BankRevision != 0 {
		return nil, fmt.Errorf("bank_revision requires bank_content_id")
	}
	if p.ContestCode != "" && !ValidTagCode(p.ContestCode, FacetContest) {
		return nil, fmt.Errorf("contest_code must be a contest tag code")
	}
	if p.Year != 0 && (p.Year < 1900 || p.Year > 2100) {
		return nil, fmt.Errorf("year must be between 1900 and 2100")
	}
	for _, field := range []struct {
		value string
		max   int
	}{{p.PartLabel, 20}, {p.Round, 40}, {p.ProblemNumber, 20}, {p.SourceTitle, 200}} {
		if !utf8.ValidString(field.value) || utf8.RuneCountInString(field.value) > field.max {
			return nil, fmt.Errorf("provenance text exceeds its length limit")
		}
	}
	return &p, nil
}
