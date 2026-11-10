package seed

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

var competitionFixture = map[string]string{
	"math/junior-framework/meta.yaml": `curriculum: junior-framework
name: 初中框架
stage: junior
`,
	"math/junior-framework/kp-framework.yaml": `subject: math
curriculum: junior-framework
points:
  - {code: math.junior.framework.7, name: 七年级, level: 1}
  - {code: math.junior.framework.7.1, name: 数与式, level: 2, parent: math.junior.framework.7}
  - {code: math.junior.framework.7.1.1, name: 整除, level: 3, parent: math.junior.framework.7.1, grade_range: [7, 7], summary: 课内整除概念。}
`,
	"competition/math/math-olympiad/meta.yaml": `track: math-olympiad
name: 数学竞赛（待审核）
version: 0.1.0-draft
levels:
  - {code: junior-league, name: 初中联赛, sort_order: 1, stages: [junior]}
  - {code: senior-league, name: 高中联赛, sort_order: 2, stages: [senior]}
`,
	"competition/math/math-olympiad/kp-framework.yaml": `subject: math
track: math-olympiad
points:
  - {code: math.comp.matholympiad.1, name: 数论, level: 1}
  - {code: math.comp.matholympiad.1.1, name: 同余, level: 2, parent: math.comp.matholympiad.1}
  - {code: math.comp.matholympiad.1.1.1, name: 同余运算, level: 3, parent: math.comp.matholympiad.1.1, competition_level: junior-league, summary: 同余的加减乘运算。}
  - {code: math.comp.matholympiad.1.1.2, name: 费马小定理, level: 3, parent: math.comp.matholympiad.1.1, competition_level: senior-league, summary: 素数模下的幂。}
`,
	"competition/math/math-olympiad/edges.yaml": `edges:
  - {from: math.junior.framework.7.1.1, to: math.comp.matholympiad.1.1.1, type: EXTENDS, weight: 0.8, source: LLM_SUGGESTED}
  - {from: math.junior.framework.7.1.1, to: math.comp.matholympiad.1.1.2, type: PREREQUISITE, weight: 0.6, source: LLM_SUGGESTED}
  - {from: math.comp.matholympiad.1.1.1, to: math.comp.matholympiad.1.1.2, type: PREREQUISITE, weight: 0.9, source: LLM_SUGGESTED}
`,
	"competition/tags.yaml": `tags:
  - {code: contest.math.league, facet: contest, subject: math, track: math-olympiad, name: 数学联赛, organizer: 测试主办方, stages: [senior]}
  - {code: topic.math.number-theory, facet: topic, subject: math, name: 数论, stages: [junior, senior]}
`,
}

func writeCompetitionFixture(t *testing.T, overrides map[string]string) string {
	t.Helper()
	dir := t.TempDir()
	files := map[string]string{}
	for name, body := range competitionFixture {
		files[name] = body
	}
	for name, body := range overrides {
		files[name] = body
	}
	for name, body := range files {
		if body == "" {
			continue
		}
		path := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

func TestValidateCompetitionTrackFixture(t *testing.T) {
	dir := writeCompetitionFixture(t, nil)
	r, err := Validate(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(r.Errors) != 0 {
		t.Fatalf("valid competition fixture rejected: %v", r.Errors)
	}
	if r.TrackCount != 1 || r.TagCount != 2 || r.PointCount != 7 {
		t.Fatalf("unexpected counts: %+v", r)
	}
	ds, err := Load(dir)
	if err != nil {
		t.Fatal(err)
	}
	if ds.Tracks[0].Subject != "math" || ds.Tracks[0].metadata().ReviewStatus != "draft" {
		t.Fatalf("track subject/metadata defaults: %+v", ds.Tracks[0])
	}
	for _, p := range ds.Points {
		if strings.HasPrefix(p.Code, "math.comp.") && (p.Track != "math-olympiad" || p.Curriculum != "") {
			t.Fatalf("track header not applied: %+v", p)
		}
	}
}

func TestValidateCompetitionRejections(t *testing.T) {
	const trackKP = "competition/math/math-olympiad/kp-framework.yaml"
	const trackEdges = "competition/math/math-olympiad/edges.yaml"
	const trackMeta = "competition/math/math-olympiad/meta.yaml"
	header := "subject: math\ntrack: math-olympiad\npoints:\n  - {code: math.comp.matholympiad.1, name: 数论, level: 1}\n  - {code: math.comp.matholympiad.1.1, name: 同余, level: 2, parent: math.comp.matholympiad.1}\n"
	leaf := func(extra string) string {
		return header + "  - {code: math.comp.matholympiad.1.1.1, name: 同余运算, level: 3, parent: math.comp.matholympiad.1.1, summary: x" + extra + "}\n"
	}
	for _, tt := range []struct {
		name      string
		overrides map[string]string
		want      string
	}{
		{"missing competition level", map[string]string{trackKP: leaf(""), trackEdges: "edges: []\n"}, "competition_level"},
		{"unknown competition level", map[string]string{trackKP: leaf(", competition_level: national"), trackEdges: "edges: []\n"}, "competition_level"},
		{"grade range on track node", map[string]string{trackKP: leaf(", competition_level: junior-league, grade_range: [8, 8]"), trackEdges: "edges: []\n"}, "不挂 grade_range"},
		{"level 2 competition level", map[string]string{trackKP: strings.Replace(leaf(", competition_level: junior-league"), "level: 2,", "level: 2, competition_level: junior-league,", 1), trackEdges: "edges: []\n"}, "只有 level 3"},
		{"code pattern", map[string]string{trackKP: strings.ReplaceAll(leaf(", competition_level: junior-league"), "matholympiad", "mo"), trackEdges: "edges: []\n"}, "编码规则"},
		{"curriculum and track", map[string]string{trackKP: strings.Replace(leaf(", competition_level: junior-league"), "track: math-olympiad", "curriculum: junior-framework\ntrack: math-olympiad", 1), trackEdges: "edges: []\n"}, "同时声明"},
		{"undefined track", map[string]string{trackKP: strings.Replace(leaf(", competition_level: junior-league"), "track: math-olympiad", "track: math-missing", 1), trackEdges: "edges: []\n"}, "未定义"},
		{"extends from track", map[string]string{trackEdges: "edges:\n  - {from: math.comp.matholympiad.1.1.1, to: math.junior.framework.7.1.1, type: EXTENDS, weight: 1, source: LLM_SUGGESTED}\n"}, "EXTENDS"},
		{"extends inside track", map[string]string{trackEdges: "edges:\n  - {from: math.comp.matholympiad.1.1.1, to: math.comp.matholympiad.1.1.2, type: EXTENDS, weight: 1, source: LLM_SUGGESTED}\n"}, "EXTENDS"},
		{"track prerequisite of curriculum", map[string]string{trackEdges: "edges:\n  - {from: math.comp.matholympiad.1.1.1, to: math.junior.framework.7.1.1, type: PREREQUISITE, weight: 1, source: LLM_SUGGESTED}\n"}, "前置"},
		{"no levels", map[string]string{trackMeta: "track: math-olympiad\nname: 数学竞赛\n"}, "levels"},
		{"bad track code", map[string]string{trackMeta: strings.Replace(competitionFixture[trackMeta], "track: math-olympiad", "track: matholympiad", 1)}, "code 须为"},
		{"tag facet mismatch", map[string]string{"competition/tags.yaml": "tags:\n  - {code: topic.math.league, facet: contest, subject: math, name: 联赛, stages: [senior]}\n"}, "facet"},
		{"tag stages", map[string]string{"competition/tags.yaml": "tags:\n  - {code: topic.math.x, facet: topic, subject: math, name: 专题, stages: [college]}\n"}, "stages"},
		{"tag year", map[string]string{"competition/tags.yaml": "tags:\n  - {code: contest.math.x, facet: contest, subject: math, name: 杯赛, stages: [junior], whitelist_years: [1999]}\n"}, "whitelist_years"},
		{"tag visibility", map[string]string{"competition/tags.yaml": "tags:\n  - {code: topic.math.x, facet: topic, subject: math, name: 专题, stages: [junior], visibility: secret}\n"}, "visibility"},
		{"tag duplicate name", map[string]string{"competition/tags.yaml": "tags:\n  - {code: topic.math.x, facet: topic, subject: math, name: 专题, stages: [junior]}\n  - {code: topic.math.y, facet: topic, subject: math, name: 专题, stages: [junior]}\n"}, "名称重复"},
		{"tag unknown track", map[string]string{"competition/tags.yaml": "tags:\n  - {code: topic.math.x, facet: topic, subject: math, track: math-missing, name: 专题, stages: [junior]}\n"}, "未定义"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			r, err := Validate(writeCompetitionFixture(t, tt.overrides))
			if err != nil {
				t.Fatal(err)
			}
			if !strings.Contains(strings.Join(r.Errors, "\n"), tt.want) {
				t.Fatalf("want error containing %q; got %v", tt.want, r.Errors)
			}
		})
	}
}

func TestLoadRejectsMetaWithCurriculumAndTrack(t *testing.T) {
	dir := writeCompetitionFixture(t, map[string]string{
		"competition/math/math-olympiad/meta.yaml": "track: math-olympiad\ncurriculum: junior-framework\nname: x\n",
	})
	if _, err := Load(dir); err == nil || !strings.Contains(err.Error(), "同时声明") {
		t.Fatalf("meta with curriculum and track must fail: %v", err)
	}
}

func TestValidateMappingRejectsTrackNodes(t *testing.T) {
	dir := writeCompetitionFixture(t, map[string]string{
		"math/junior-framework/mappings.yaml": "mappings:\n  - {from: math.junior.framework.7.1.1, to: math.comp.matholympiad.1.1.1, relation: PARTIAL}\n",
	})
	r, err := Validate(dir)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(strings.Join(r.Errors, "\n"), "竞赛轨道节点") {
		t.Fatalf("mapping to track node must be rejected: %v", r.Errors)
	}
}

func TestTrackCoverage(t *testing.T) {
	manifest := "scope: 测试\ncurricula:\n  - {subject: math, curriculum: junior-framework, grade_min: 7, grade_max: 7, min_concepts_per_grade: 1}\ntracks:\n  - {subject: math, track: math-olympiad, min_nodes_per_level: %d}\n"
	ds, err := Load(writeCompetitionFixture(t, map[string]string{"coverage.yaml": strings.Replace(manifest, "%d", "1", 1)}))
	if err != nil {
		t.Fatal(err)
	}
	report := ReportCoverage(ds)
	if len(report.Errors) != 0 || len(report.Tracks) != 1 || report.Tracks[0].Nodes != 2 || report.Tracks[0].ReviewStatus != "draft" {
		t.Fatalf("track coverage: %+v", report)
	}
	ds, err = Load(writeCompetitionFixture(t, map[string]string{"coverage.yaml": strings.Replace(manifest, "%d", "2", 1)}))
	if err != nil {
		t.Fatal(err)
	}
	report = ReportCoverage(ds)
	if len(report.Tracks[0].MissingLevels) != 2 || !strings.Contains(strings.Join(report.Errors, "\n"), "节点不足") {
		t.Fatalf("insufficient track coverage must be reported: %+v", report)
	}
	ds.Coverage.Tracks[0].Track = "math-missing"
	if report := ReportCoverage(ds); !strings.Contains(strings.Join(report.Errors, "\n"), "不存在的竞赛轨道") {
		t.Fatalf("unknown track: %v", report.Errors)
	}
}

func TestCompareCompetitionEntities(t *testing.T) {
	p := Point{Code: "math.comp.matholympiad.1.1.1", Name: "同余运算", Level: 3, Parent: "math.comp.matholympiad.1.1",
		Summary: "s", Subject: "math", Track: "math-olympiad", CompetitionLevel: "junior-league"}
	dp := dbPoint{Code: p.Code, SubjectID: 1, Name: p.Name, Level: 3, Summary: "s", Track: "math-olympiad", CompetitionLevel: "junior-league"}
	if ch := comparePoint(p, 1, p.Parent, dp); len(ch) != 0 {
		t.Fatalf("identical track node reported changes: %v", ch)
	}
	dp.Track, dp.CompetitionLevel = "", ""
	if ch := comparePoint(p, 1, p.Parent, dp); len(ch) != 2 {
		t.Fatalf("track and level differences expected: %v", ch)
	}

	ds, err := Load(writeCompetitionFixture(t, nil))
	if err != nil {
		t.Fatal(err)
	}
	track := ds.Tracks[0]
	same := dbTrack{Code: track.Code, SubjectID: 1, Name: track.Name,
		Levels:   []byte(`[{"code":"junior-league","name":"初中联赛","sort_order":1,"stages":["junior"]},{"code":"senior-league","name":"高中联赛","sort_order":2,"stages":["senior"]}]`),
		Metadata: []byte(`{"version":"0.1.0-draft","review_status":"draft"}`)}
	if ch := compareTrack(track, 1, same); len(ch) != 0 {
		t.Fatalf("identical track reported changes: %v", ch)
	}
	changed := same
	changed.Levels = []byte(`[]`)
	changed.Metadata = []byte(`{}`)
	if ch := compareTrack(track, 1, changed); len(ch) != 2 {
		t.Fatalf("levels and metadata differences expected: %v", ch)
	}

	tag := ds.Tags[0]
	dt := dbTag{Code: tag.Code, Facet: tag.Facet, SubjectID: 1, Track: tag.Track, Name: tag.Name, Organizer: tag.Organizer,
		Stages: tag.Stages, Visibility: "visible", Origin: "seed"}
	if ch := compareTag(tag, 1, dt); len(ch) != 0 {
		t.Fatalf("identical tag reported changes: %v", ch)
	}
	dt.WhitelistYears = []int16{2024}
	dt.Visibility = "hidden"
	if ch := compareTag(tag, 1, dt); len(ch) != 2 {
		t.Fatalf("years and visibility differences expected: %v", ch)
	}
	dt.Origin = "proposal"
	if ch := compareTag(tag, 1, dt); len(ch) != 3 || !strings.Contains(ch[0], "origin") {
		t.Fatalf("proposal-origin collision must be reported: %v", ch)
	}
}

func TestDiffStateCompetitionTagsAndTracks(t *testing.T) {
	ds, err := Load(writeCompetitionFixture(t, nil))
	if err != nil {
		t.Fatal(err)
	}
	st := &dbState{
		tracks: map[string]dbTrack{},
		tags: map[string]dbTag{
			"topic.math.old":      {ID: 1, Code: "topic.math.old", SubjectID: 1, Origin: "seed"},
			"topic.s1.p00000001":  {ID: 2, Code: "topic.s1.p00000001", SubjectID: 1, Origin: "proposal"},
			"topic.physics.other": {ID: 3, Code: "topic.physics.other", SubjectID: 2, Origin: "seed"},
			"topic.math.retired":  {ID: 4, Code: "topic.math.retired", SubjectID: 1, Origin: "seed", Deprecated: true},
		},
	}
	d := diffState(ds, st, map[string]int16{"math": 1})
	if len(d.AddedTracks) != 1 || len(d.AddedTags) != 2 {
		t.Fatalf("new track and tags expected: %+v", d)
	}
	if len(d.OrphanTags) != 1 || d.OrphanTags[0].Key != "topic.math.old" {
		t.Fatalf("only in-scope, active seed tags are orphans: %+v", d.OrphanTags)
	}
	if d.Clean() {
		t.Fatal("diff with additions cannot be clean")
	}
}
