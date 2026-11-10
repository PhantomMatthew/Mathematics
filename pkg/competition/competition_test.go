package competition

import (
	"strings"
	"testing"
)

func TestValidateLevels(t *testing.T) {
	valid := []Level{
		{Code: "junior-league", Name: "初中联赛", SortOrder: 1, Stages: []string{"junior"}},
		{Code: "csp-j-round1", Name: "CSP-J 第一轮", SortOrder: 2, Stages: []string{"primary", "junior", "senior"}},
	}
	if err := ValidateLevels(valid); err != nil {
		t.Fatal(err)
	}
	if level, ok := FindLevel(valid, "csp-j-round1"); !ok || len(level.Stages) != 3 {
		t.Fatalf("FindLevel: %+v %v", level, ok)
	}
	if _, ok := FindLevel(valid, "missing"); ok {
		t.Fatal("found a missing level")
	}
	tooMany := make([]Level, MaxLevels+1)
	for i := range tooMany {
		tooMany[i] = Level{Code: strings.Repeat("a", i+1), Name: "x", Stages: []string{"junior"}}
	}
	for name, levels := range map[string][]Level{
		"empty":       nil,
		"too many":    tooMany,
		"bad code":    {{Code: "Junior", Name: "x", Stages: []string{"junior"}}},
		"long code":   {{Code: strings.Repeat("a", 31), Name: "x", Stages: []string{"junior"}}},
		"duplicate":   {valid[0], valid[0]},
		"blank name":  {{Code: "a", Name: " ", Stages: []string{"junior"}}},
		"long name":   {{Code: "a", Name: strings.Repeat("名", 51), Stages: []string{"junior"}}},
		"no stage":    {{Code: "a", Name: "x"}},
		"bad stage":   {{Code: "a", Name: "x", Stages: []string{"college"}}},
		"dup stage":   {{Code: "a", Name: "x", Stages: []string{"junior", "junior"}}},
		"four stages": {{Code: "a", Name: "x", Stages: []string{"primary", "junior", "senior", "junior"}}},
	} {
		if err := ValidateLevels(levels); err == nil {
			t.Errorf("%s: accepted invalid levels", name)
		}
	}
}

func TestTrackMetadata(t *testing.T) {
	if m := (TrackMetadata{Version: "0.1.0-draft"}).WithDefaults(); m.ReviewStatus != "draft" {
		t.Fatalf("draft default: %+v", m)
	}
	reviewed := TrackMetadata{Version: "1.0.0", ReviewStatus: "reviewed", ReviewedBy: "coach", ReviewedAt: "2026-10-30T08:00:00Z"}
	if err := reviewed.Validate(); err != nil {
		t.Fatal(err)
	}
	for _, invalid := range []TrackMetadata{
		{Version: "1.0.0-draft", ReviewStatus: "reviewed", ReviewedBy: "coach", ReviewedAt: reviewed.ReviewedAt},
		{Version: "1.0.0", ReviewStatus: "reviewed", ReviewedBy: "ai-draft-pending-teacher-review", ReviewedAt: reviewed.ReviewedAt},
		{Version: "1.0.0", ReviewStatus: "reviewed", ReviewedBy: "coach", ReviewedAt: "yesterday"},
		{ReviewStatus: "approved"},
		{BasedOn: strings.Repeat("x", 501)},
	} {
		if err := invalid.Validate(); err == nil {
			t.Errorf("accepted invalid metadata: %+v", invalid)
		}
	}
	if got := DecodeTrackMetadata([]byte(`{"review_status":"reviewed"}`)); got.ReviewStatus != "unreviewed" {
		t.Fatalf("unproven review must fall back: %+v", got)
	}
	if got := DecodeTrackMetadata([]byte(`[]`)); got.ReviewStatus != "unreviewed" {
		t.Fatalf("malformed metadata must fall back: %+v", got)
	}
}

func TestTagVocabulary(t *testing.T) {
	if !ValidTagCode("contest.math.cmo", FacetContest) || !ValidTagCode("topic.s1.p1a2b3c4d", FacetTopic) {
		t.Fatal("rejected valid tag codes")
	}
	for _, c := range []struct{ code, facet string }{
		{"topic.math.x", FacetContest},
		{"contest.math", FacetContest},
		{"contest.Math.x", FacetContest},
		{"contest.math.x", "other"},
		{"contest.math." + strings.Repeat("a", 60), FacetContest},
	} {
		if ValidTagCode(c.code, c.facet) {
			t.Errorf("accepted %q as %s", c.code, c.facet)
		}
	}
	if TagType(FacetContest, 1) != "COMP_CONTEST:1" || TagType(FacetTopic, 12) != "COMP_TOPIC:12" || TagType("x", 1) != "" {
		t.Fatal("unexpected tag types")
	}
	if len(TagType(FacetContest, 32767)) > 20 {
		t.Fatal("tag type exceeds tags.type VARCHAR(20)")
	}
	for _, reserved := range []string{"COMP_CONTEST:1", " comp_topic:2", "COMP_"} {
		if !IsReservedTagType(reserved) {
			t.Errorf("%q must be reserved", reserved)
		}
	}
	for _, free := range []string{"CAUSE", "CUSTOM", "COMPLEX"} {
		if IsReservedTagType(free) {
			t.Errorf("%q must not be reserved", free)
		}
	}
}

func TestEnabledStagesAndAccess(t *testing.T) {
	t.Setenv(EnabledStagesEnv, "")
	if len(EnabledStages()) != 0 {
		t.Fatal("empty configuration must disable competition")
	}
	t.Setenv(EnabledStagesEnv, "junior, senior")
	enabled := EnabledStages()
	if !enabled["junior"] || !enabled["senior"] || enabled["primary"] {
		t.Fatalf("parsed stages: %v", enabled)
	}
	t.Setenv(EnabledStagesEnv, "junior,college")
	if len(EnabledStages()) != 0 {
		t.Fatal("malformed configuration must disable competition")
	}

	grade := func(g int16) *int16 { return &g }
	if ok, reason := AccessAllowed(map[string]bool{}, nil); ok || reason != ReasonDisabled {
		t.Fatalf("disabled: %v %s", ok, reason)
	}
	if ok, _ := AccessAllowed(enabled, grade(8)); !ok {
		t.Fatal("junior learner must be allowed")
	}
	if ok, reason := AccessAllowed(enabled, grade(3)); ok || reason != ReasonStageDisabled {
		t.Fatalf("primary learner: %v %s", ok, reason)
	}
	if ok, reason := AccessAllowed(enabled, grade(0)); ok || reason != ReasonStageDisabled {
		t.Fatalf("invalid grade: %v %s", ok, reason)
	}
	if ok, _ := AccessAllowed(enabled, nil); !ok {
		t.Fatal("users without a grade may browse enabled stages")
	}
}

func TestDecodeMistakeProvenance(t *testing.T) {
	p, err := DecodeMistakeProvenance([]byte(`{"bank_content_id":"6f1c1f9e-8f0a-4d7b-9a51-2c3c4d5e6f70","bank_revision":2,"part_label":"(1)","contest_code":"contest.math.cmo","year":2024,"round":"第一试","problem_number":"3","source_title":"2024 联赛"}`))
	if err != nil || p.BankRevision != 2 || p.Year != 2024 {
		t.Fatalf("valid provenance: %+v %v", p, err)
	}
	if _, err := DecodeMistakeProvenance([]byte(`{"source_title":"自录"}`)); err != nil {
		t.Fatal(err)
	}
	for name, raw := range map[string]string{
		"empty":         ``,
		"null":          `null`,
		"array":         `[]`,
		"unknown field": `{"extra":1}`,
		"trailing":      `{} {}`,
		"bad uuid":      `{"bank_content_id":"x","bank_revision":1}`,
		"no revision":   `{"bank_content_id":"6f1c1f9e-8f0a-4d7b-9a51-2c3c4d5e6f70"}`,
		"orphan rev":    `{"bank_revision":1}`,
		"topic code":    `{"contest_code":"topic.math.x"}`,
		"year":          `{"year":1800}`,
		"long title":    `{"source_title":"` + strings.Repeat("题", 201) + `"}`,
		"oversized":     `{"source_title":"` + strings.Repeat("a", MaxProvenanceBytes) + `"}`,
	} {
		if _, err := DecodeMistakeProvenance([]byte(raw)); err == nil {
			t.Errorf("%s: accepted invalid provenance", name)
		}
	}
}
