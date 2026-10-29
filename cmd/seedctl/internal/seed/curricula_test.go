// 多教材版本：编码规则、meta/mappings 校验与 diff 纯逻辑单测（不需要数据库）。
package seed

import (
	"strings"
	"testing"
)

func TestKpCodeRegexp(t *testing.T) {
	rjb := kpCodeRegexp("math", "junior", "rjb")
	bsd := kpCodeRegexp("math", "junior", "bsd")
	cases := []struct {
		re   string
		code string
		want bool
	}{
		{"rjb", "math.junior.9.2.1", true},
		{"rjb", "math.junior.bsd.9.2.1", false}, // 默认版本不带版本段
		{"rjb", "physics.junior.9.2.1", false},
		{"bsd", "math.junior.bsd.9.2.1", true},
		{"bsd", "math.junior.9.2.1", false}, // 非默认版本必须带版本段
		{"bsd", "math.junior.xyz.9.2.1", false},
	}
	for _, c := range cases {
		re := rjb
		if c.re == "bsd" {
			re = bsd
		}
		if got := re.MatchString(c.code); got != c.want {
			t.Errorf("%s %q = %v, want %v", c.re, c.code, got, c.want)
		}
	}
}

func TestValidateMultiCurriculum(t *testing.T) {
	r, err := Validate("testdata/multi")
	if err != nil {
		t.Fatal(err)
	}
	if len(r.Errors) != 0 {
		t.Fatalf("合法多版本种子不应有错误: %v", r.Errors)
	}
	if r.CurriculumCount != 2 || r.MappingCount != 1 {
		t.Errorf("curricula=%d mappings=%d, want 2/1", r.CurriculumCount, r.MappingCount)
	}
	ds, err := Load("testdata/multi")
	if err != nil {
		t.Fatal(err)
	}
	if m := ds.Mappings[0]; m.Curriculum != "junior-bsd" || m.Subject != "math" {
		t.Errorf("mapping 归属回填错误: %+v", m)
	}
}

func TestValidateRejectsCodeWithoutCurriculumSegment(t *testing.T) {
	r, err := Validate("testdata/badcode")
	if err != nil {
		t.Fatal(err)
	}
	if len(r.Errors) != 1 || !strings.Contains(r.Errors[0], "编码规则") {
		t.Fatalf("应报版本编码规则错误: %v", r.Errors)
	}
}

func TestValidateMappings(t *testing.T) {
	pt := func(code, cur string, level int) Point {
		return Point{Code: code, Subject: "math", Curriculum: cur, Level: level}
	}
	by := map[string]Point{
		"a":   pt("a", "junior-rjb", 3),
		"b":   pt("b", "junior-bsd", 3),
		"a2":  pt("a2", "junior-rjb", 3),
		"b2":  pt("b2", "junior-bsd", 2),
		"phy": {Code: "phy", Subject: "physics", Curriculum: "junior-bsd", Level: 3},
	}
	mp := func(from, to, rel string, w float64) Mapping {
		return Mapping{From: from, To: to, Relation: rel, Weight: w, Subject: "math", Curriculum: "junior-bsd"}
	}
	cases := []struct {
		name string
		m    []Mapping
		want string // 期望错误子串；空 = 无错误
	}{
		{"ok", []Mapping{mp("b", "a", "EQUIVALENT", 0)}, ""},
		{"self", []Mapping{mp("b", "b", "EQUIVALENT", 1)}, "自映射"},
		{"missing", []Mapping{mp("b", "zz", "EQUIVALENT", 1)}, "端点未定义"},
		{"same curriculum", []Mapping{mp("a", "a2", "EQUIVALENT", 1)}, "不同教材版本"},
		{"cross subject", []Mapping{mp("b", "phy", "PARTIAL", 1)}, "同一学科"},
		{"non leaf", []Mapping{mp("b2", "a", "PARTIAL", 1)}, "level 3"},
		{"bad relation", []Mapping{mp("b", "a", "SAME", 1)}, "relation 非法"},
		{"bad weight", []Mapping{mp("b", "a", "PARTIAL", 1.5)}, "weight"},
		{"reverse duplicate", []Mapping{mp("b", "a", "EQUIVALENT", 1), mp("a", "b", "EQUIVALENT", 1)}, "重复"},
	}
	for _, c := range cases {
		r := &Result{}
		validateMappings(r, c.m, by)
		joined := strings.Join(r.Errors, "\n")
		if c.want == "" && len(r.Errors) != 0 || c.want != "" && !strings.Contains(joined, c.want) {
			t.Errorf("%s: errors = %v, want contains %q", c.name, r.Errors, c.want)
		}
	}
}

func TestCompareCurriculumMappingAndPoint(t *testing.T) {
	c := Curriculum{Code: "junior-bsd", Name: "北师大版初中", Publisher: "北师大", Stage: "junior", SortOrder: 2}
	dc := dbCurriculum{Code: "junior-bsd", Name: "北师大版初中", Publisher: "北师大", Stage: "junior", SortOrder: 2}
	if ch := compareCurriculum(c, dc); len(ch) != 0 {
		t.Errorf("一致不应有差异: %v", ch)
	}
	dc.Name, dc.Deprecated = "旧名", true
	if ch := compareCurriculum(c, dc); len(ch) != 2 {
		t.Errorf("应报 name/deprecated 两处: %v", ch)
	}

	m := Mapping{From: "a", To: "b", Relation: "EQUIVALENT"} // weight 缺省 = 1.0
	if ch := compareMapping(m, dbMapping{From: "b", To: "a", Relation: "EQUIVALENT", Weight: 1}); len(ch) != 0 {
		t.Errorf("缺省 weight 与方向相反不应误报: %v", ch)
	}
	if ch := compareMapping(m, dbMapping{Relation: "PARTIAL", Weight: 0.5}); len(ch) != 2 {
		t.Errorf("应报 relation/weight: %v", ch)
	}
	if mappingKey("a", "b") != mappingKey("b", "a") {
		t.Error("mappingKey 应对称")
	}

	p := Point{Code: "x.1", Name: "n", Level: 1, Subject: "math", Curriculum: "junior-bsd"}
	if ch := comparePoint(p, 1, "", dbPoint{Code: "x.1", SubjectID: 1, Name: "n", Level: 1, Curriculum: "junior-rjb"}); len(ch) != 1 {
		t.Errorf("curriculum 变化应报 1 处: %v", ch)
	}
}

func TestDiffStateCurriculaAndMappings(t *testing.T) {
	ds := &Dataset{
		Curricula: []Curriculum{
			{Subject: "math", Code: "junior-rjb", Name: "人教版初中", Stage: "junior"},
			{Subject: "math", Code: "junior-bsd", Name: "北师大版初中", Stage: "junior"},
			{Subject: "math", Code: "legacy", Name: "legacy", Synthesized: true},
		},
		Mappings: []Mapping{{From: "b", To: "a", Relation: "EQUIVALENT"}},
	}
	st := &dbState{
		byCode: map[string]dbPoint{}, edgeByKey: map[string]dbEdge{},
		curricula: map[string]dbCurriculum{
			curriculumKey(1, "junior-rjb"): {ID: 1, SubjectID: 1, Code: "junior-rjb", Name: "人教版初中", Stage: "junior"},
			curriculumKey(1, "legacy"):     {ID: 2, SubjectID: 1, Code: "legacy", Name: "老版本"},
		},
		mappings: map[string]dbMapping{
			mappingKey("a", "b"): {ID: 1, From: "a", To: "b", Relation: "EQUIVALENT", Weight: 1},
			mappingKey("x", "y"): {ID: 2, From: "x", To: "y", Relation: "PARTIAL", Weight: 0.5},
		},
	}
	d := diffState(ds, st, map[string]int16{"math": 1})
	if len(d.AddedCurricula) != 1 || d.AddedCurricula[0].Key != "math/junior-bsd" || d.CleanCurricula != 2 {
		t.Errorf("curricula diff 不符: added=%v clean=%d", d.AddedCurricula, d.CleanCurricula)
	}
	if d.CleanMappings != 1 || len(d.OrphanMappings) != 1 || len(d.AddedMappings) != 0 {
		t.Errorf("mappings diff 不符: %+v", d)
	}
	if d.Clean() {
		t.Error("有新增版本 / 仅库映射时不应 Clean")
	}
}
