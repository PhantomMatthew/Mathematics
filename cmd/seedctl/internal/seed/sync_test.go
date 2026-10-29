// diffState / comparePoint 纯逻辑单元测试（不需要数据库）。
package seed

import "testing"

func i32(v int32) *int32 { return &v }
func i64(v int64) *int64 { return &v }

func TestComparePoint(t *testing.T) {
	sp := Point{
		Code: "math.junior.9.2.1", Name: "一元二次方程", Level: 3,
		Parent: "math.junior.9.2", GradeRange: []int{9, 9}, SortOrder: 10,
		Summary: "形如 ax²+bx+c=0 的方程。",
		Detail:  Detail{Formulas: []string{"x = -b/2a"}},
		Subject: "math",
	}
	same := dbPoint{
		Code: sp.Code, SubjectID: 1, ParentID: i64(2), Name: sp.Name, Level: 3,
		GradeLo: i32(9), GradeHi: i32(9), Summary: sp.Summary,
		Detail: Detail{Formulas: []string{"x = -b/2a"}}, SortOrder: 10,
	}
	if ch := comparePoint(sp, 1, "math.junior.9.2", same); len(ch) != 0 {
		t.Errorf("一致数据不应有差异: %v", ch)
	}

	// 改名 + grade_range 变化 + parent 变化应逐字段报出
	changed := same
	changed.Name = "旧名字"
	changed.GradeHi = i32(10)
	ch := comparePoint(sp, 1, "math.junior.9.3", changed)
	if len(ch) != 3 {
		t.Errorf("应报 3 处差异（name/parent/grade_range）, got %v", ch)
	}

	// nil 与空切片 detail 视为相等（库中 NULL vs 种子省略）
	noDetail := Point{Code: "a.b", Name: "x", Level: 1, Subject: "math"}
	if ch := comparePoint(noDetail, 1, "", dbPoint{Code: "a.b", SubjectID: 1, Name: "x", Level: 1}); len(ch) != 0 {
		t.Errorf("空 detail 不应误报: %v", ch)
	}
}

func TestCompareEdgeWeightPrecision(t *testing.T) {
	// weight 列是 REAL（float4）：0.8 存库后转回 float64 有精度尾差，先转 float32 比较应判一致
	e := Edge{From: "a", To: "b", Type: "PREREQUISITE", Weight: 0.8, Source: "MANUAL", ReviewedBy: "admin"}
	de := dbEdge{From: "a", To: "b", Type: "PREREQUISITE", Weight: float32(0.8), Source: "MANUAL", Reviewed: true, ReviewedBy: "admin"}
	if ch := compareEdge(e, de); len(ch) != 0 {
		t.Errorf("float4 精度不应误报: %v", ch)
	}
	// LLM_SUGGESTED 导入为 reviewed=false
	e.Source = "LLM_SUGGESTED"
	e.ReviewedBy = ""
	de.Reviewed = true
	ch := compareEdge(e, de)
	if len(ch) != 3 {
		t.Errorf("source/reviewed/reviewed_by 三处差异, got %v", ch)
	}
}

func TestDiffState(t *testing.T) {
	ds := &Dataset{
		Points: []Point{
			{Code: "s.1", Name: "章", Level: 1, Subject: "math"},
			{Code: "s.1.1", Name: "节", Level: 2, Parent: "s.1", Subject: "math"},
			{Code: "s.1.1.1", Name: "点新名", Level: 3, Parent: "s.1.1", GradeRange: []int{9, 9}, SortOrder: 10, Summary: "s", Subject: "math"},
			{Code: "s.1.1.2", Name: "新点", Level: 3, Parent: "s.1.1", GradeRange: []int{9, 9}, SortOrder: 20, Summary: "s", Subject: "math"},
		},
		Edges: []Edge{
			{From: "s.1.1.1", To: "s.1.1.2", Type: "PREREQUISITE", Weight: 1, Source: "MANUAL", ReviewedBy: "admin"},
		},
	}
	st := &dbState{
		byCode:    map[string]dbPoint{},
		edgeByKey: map[string]dbEdge{},
	}
	st.points = []dbPoint{
		{ID: 1, Code: "s.1", SubjectID: 1, Name: "章", Level: 1},                     // 一致
		{ID: 2, Code: "s.1.1", SubjectID: 1, ParentID: i64(1), Name: "节", Level: 2}, // 一致
		{ID: 3, Code: "s.1.1.1", SubjectID: 1, ParentID: i64(2), Name: "点旧名", Level: 3,
			GradeLo: i32(9), GradeHi: i32(9), SortOrder: 10, Summary: "s"}, // name 变更
		{ID: 4, Code: "s.9.9.9", SubjectID: 1, Name: "残留", Level: 1}, // 仅库中存在
	}
	for _, p := range st.points {
		st.byCode[p.Code] = p
	}

	r := diffState(ds, st, map[string]int16{"math": 1})
	if len(r.AddedPoints) != 1 || r.AddedPoints[0].Key != "s.1.1.2" {
		t.Errorf("新增应为 s.1.1.2, got %+v", r.AddedPoints)
	}
	if len(r.ChangedPoints) != 1 || r.ChangedPoints[0].Key != "s.1.1.1" {
		t.Errorf("变更应为 s.1.1.1, got %+v", r.ChangedPoints)
	}
	if len(r.OrphanPoints) != 1 || r.OrphanPoints[0].Key != "s.9.9.9" {
		t.Errorf("仅库中存在应为 s.9.9.9, got %+v", r.OrphanPoints)
	}
	if r.CleanPoints != 2 {
		t.Errorf("一致知识点应为 2, got %d", r.CleanPoints)
	}
	if len(r.AddedEdges) != 1 || r.CleanEdges != 0 {
		t.Errorf("边应 1 新增 0 一致, got added=%+v clean=%d", r.AddedEdges, r.CleanEdges)
	}
	if r.Clean() {
		t.Error("有差异时不应判 CLEAN")
	}
}

func TestCatalogLogKeepVersions(t *testing.T) {
	t.Setenv("SEEDCTL_CATALOG_LOG_KEEP_VERSIONS", "")
	if got := CatalogLogKeepVersions(); got != 50 {
		t.Errorf("空 env 应默认 50, got %d", got)
	}
	t.Setenv("SEEDCTL_CATALOG_LOG_KEEP_VERSIONS", "10")
	if got := CatalogLogKeepVersions(); got != 10 {
		t.Errorf("env=10 应返回 10, got %d", got)
	}
	t.Setenv("SEEDCTL_CATALOG_LOG_KEEP_VERSIONS", "abc")
	if got := CatalogLogKeepVersions(); got != 50 {
		t.Errorf("非法 env 应回退默认 50, got %d", got)
	}
	t.Setenv("SEEDCTL_CATALOG_LOG_KEEP_VERSIONS", "0")
	if got := CatalogLogKeepVersions(); got != 50 {
		t.Errorf("env=0 应回退默认 50, got %d", got)
	}
}
