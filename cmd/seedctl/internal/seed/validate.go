// Package seed 实现种子数据加载与校验（SEED_FORMAT.md §6）。
package seed

import (
	"fmt"
	"regexp"
	"sort"
	"strings"

	"github.com/phantommatthew/mathematics/pkg/competition"
	"github.com/phantommatthew/mathematics/pkg/education"
)

// Detail 知识点扩展内容（apply 时写入 knowledge_points.detail JSONB）。
type Detail struct {
	Formulas []string `yaml:"formulas" json:"formulas,omitempty"`
	Examples []string `yaml:"examples" json:"examples,omitempty"`
}

type Point struct {
	Code             string   `yaml:"code"`
	Name             string   `yaml:"name"`
	Level            int      `yaml:"level"`
	Parent           string   `yaml:"parent"`
	GradeRange       []int    `yaml:"grade_range"`
	SortOrder        int      `yaml:"sort_order"`
	Summary          string   `yaml:"summary"`
	Detail           Detail   `yaml:"detail"`
	Aliases          []string `yaml:"aliases"`
	Deprecated       bool     `yaml:"deprecated"`
	CompetitionLevel string   `yaml:"competition_level"` // 仅竞赛轨道第 3 级节点
	Subject          string   `yaml:"-"`                 // 文件头 subject，Load 时回填
	Curriculum       string   `yaml:"-"`                 // 文件头 curriculum，Load 时回填
	Track            string   `yaml:"-"`                 // 文件头 track（竞赛轨道），与 curriculum 二选一
}

// Track 竞赛轨道元信息（meta.yaml 的 track 字段，SEED_FORMAT.md §10）。
type Track struct {
	Code         string              `yaml:"track"`
	Subject      string              `yaml:"subject"` // 可选；缺省取同目录 kp 文件头
	Name         string              `yaml:"name"`
	SortOrder    int                 `yaml:"sort_order"`
	Deprecated   bool                `yaml:"deprecated"`
	Levels       []competition.Level `yaml:"levels"`
	Version      string              `yaml:"version"`
	ReviewStatus string              `yaml:"review_status"`
	BasedOn      string              `yaml:"based_on"`
	ReviewedBy   string              `yaml:"reviewed_by"`
	ReviewedAt   string              `yaml:"reviewed_at"`

	Dir string `yaml:"-"`
}

func (t Track) metadata() competition.TrackMetadata {
	return (competition.TrackMetadata{
		Version: t.Version, ReviewStatus: t.ReviewStatus, BasedOn: t.BasedOn,
		ReviewedBy: t.ReviewedBy, ReviewedAt: t.ReviewedAt,
	}).WithDefaults()
}

// CompetitionTag 竞赛标签词表条目（tags*.yaml，SEED_FORMAT.md §10）。
// 白名单年份只能由运营方在法律审查后填写。
type CompetitionTag struct {
	Code           string   `yaml:"code"`
	Facet          string   `yaml:"facet"` // contest / topic
	Subject        string   `yaml:"subject"`
	Track          string   `yaml:"track"`
	Name           string   `yaml:"name"`
	Organizer      string   `yaml:"organizer"`
	Stages         []string `yaml:"stages"`
	WhitelistYears []int    `yaml:"whitelist_years"`
	Visibility     string   `yaml:"visibility"` // visible（缺省）/ hidden / disabled
	SortOrder      int      `yaml:"sort_order"`
	Deprecated     bool     `yaml:"deprecated"`
}

func (t CompetitionTag) visibility() string {
	if t.Visibility == "" {
		return "visible"
	}
	return t.Visibility
}

type tagsFile struct {
	Tags []CompetitionTag `yaml:"tags"`
}

// Curriculum 教材版本元信息（meta.yaml，SEED_FORMAT.md §9）。
type Curriculum struct {
	Code         string `yaml:"curriculum"`
	Subject      string `yaml:"subject"` // 可选；缺省取同目录 kp 文件头
	Name         string `yaml:"name"`
	Publisher    string `yaml:"publisher"`
	Stage        string `yaml:"stage"`
	SortOrder    int    `yaml:"sort_order"`
	Deprecated   bool   `yaml:"deprecated"`
	Version      string `yaml:"version"`
	GradeMin     int    `yaml:"grade_min"`
	GradeMax     int    `yaml:"grade_max"`
	CourseScope  string `yaml:"course_scope"`
	ReviewStatus string `yaml:"review_status"`
	BasedOn      string `yaml:"based_on"`
	ReviewedBy   string `yaml:"reviewed_by"`
	ReviewedAt   string `yaml:"reviewed_at"`

	Dir         string `yaml:"-"`
	Synthesized bool   `yaml:"-"` // true = 无 meta.yaml，由 kp 文件头合成
}

// Mapping 跨教材版本知识点映射（mappings.yaml）。from 必须属于所在目录的版本。
type Mapping struct {
	From     string  `yaml:"from"`
	To       string  `yaml:"to"`
	Relation string  `yaml:"relation"` // EQUIVALENT / PARTIAL
	Weight   float64 `yaml:"weight"`   // (0,1]，缺省 1.0
	Note     string  `yaml:"note"`

	Subject    string `yaml:"-"` // 所在目录版本的 subject / code，Load 时回填
	Curriculum string `yaml:"-"`
}

type mappingsFile struct {
	Mappings []Mapping `yaml:"mappings"`
}

// DefaultCurriculum 默认教材版本（人教版）：编码不带版本段，如 math.junior.9.2.1。
const DefaultCurriculum = "junior-rjb"

// curriculumShort 版本短码：junior-bsd → bsd。
func curriculumShort(code string) string {
	if i := strings.Index(code, "-"); i >= 0 {
		return code[i+1:]
	}
	return code
}

func curriculumStage(code string) string {
	if i := strings.Index(code, "-"); i >= 0 {
		return code[:i]
	}
	return ""
}

// fillCurriculumDefaults 补全 meta 缺省：name 缺省为 code，stage 缺省取 code 前缀，weight 等由 Validate 校验。
func fillCurriculumDefaults(c *Curriculum) {
	if c.Name == "" {
		c.Name = c.Code
	}
	if c.Stage == "" {
		c.Stage = curriculumStage(c.Code)
	}
}

type Edge struct {
	From       string  `yaml:"from"`
	To         string  `yaml:"to"`
	Type       string  `yaml:"type"` // PREREQUISITE / RELATED / EXTENDS
	Weight     float64 `yaml:"weight"`
	Source     string  `yaml:"source"` // MANUAL / LLM_SUGGESTED
	ReviewedBy string  `yaml:"reviewed_by"`
	Note       string  `yaml:"note"`
}

type pointsFile struct {
	Subject    string  `yaml:"subject"`
	Curriculum string  `yaml:"curriculum"`
	Track      string  `yaml:"track"`
	Points     []Point `yaml:"points"`
}

type edgesFile struct {
	Edges []Edge `yaml:"edges"`
}

type Result struct {
	PointCount      int
	EdgeCount       int
	CurriculumCount int
	MappingCount    int
	TrackCount      int
	TagCount        int
	Errors          []string
	Warnings        []string
}

var codePattern = regexp.MustCompile(`^[a-z0-9]+(\.[a-z0-9]+)*$`)

// curriculumCodePattern 版本 code：{学段}-{版本短码}，如 junior-rjb。
var curriculumCodePattern = regexp.MustCompile(`^[a-z]+-[a-z]+$`)

// trackCodePattern 竞赛轨道 code：如 math-olympiad（与教材版本 code 区分，至少含一个连字符段）。
var trackCodePattern = regexp.MustCompile(`^[a-z]+(-[a-z0-9]+)+$`)

const (
	maxTrackCodeLength = 40
	maxPointCodeLength = 50 // knowledge_points.code VARCHAR(50)
)

// trackPointCodeRegexp 竞赛轨道节点编码：{subject}.comp.{去掉连字符的轨道 code}.{数字路径}。
func trackPointCodeRegexp(subject, trackCode string) *regexp.Regexp {
	short := strings.ReplaceAll(trackCode, "-", "")
	return regexp.MustCompile(`^` + regexp.QuoteMeta(subject) + `\.comp\.` + regexp.QuoteMeta(short) + `\.[0-9]+(\.[0-9]+)*$`)
}

// kpCodeRegexp 知识点编码（SEED_FORMAT.md §5）：默认版本 rjb 为 {subject}.{stage}.{数字路径}，
// 其他版本在学段后插入全小写字母的版本短码 {subject}.{stage}.{short}.{数字路径}。
func kpCodeRegexp(subject, stage, short string) *regexp.Regexp {
	mid := ""
	if short != "rjb" {
		mid = regexp.QuoteMeta(short) + `\.`
	}
	return regexp.MustCompile(`^` + regexp.QuoteMeta(subject) + `\.` + regexp.QuoteMeta(stage) + `\.` + mid + `[0-9]+(\.[0-9]+)*$`)
}

// Validate 加载 dir 下全部 kp-*.yaml / edges*.yaml 并执行 SEED_FORMAT.md §6 校验。
func Validate(dir string) (*Result, error) {
	ds, err := Load(dir)
	if err != nil {
		return nil, err
	}
	points, edges := ds.Points, ds.Edges

	r := &Result{PointCount: len(points), EdgeCount: len(edges),
		CurriculumCount: len(ds.Curricula), MappingCount: len(ds.Mappings),
		TrackCount: len(ds.Tracks), TagCount: len(ds.Tags)}
	byCode := make(map[string]Point, len(points))
	trackByCode := validateTracks(r, ds.Tracks)
	validateTags(r, ds.Tags, trackByCode)

	// 教材版本：meta.yaml 字段、版本 code 格式、(subject, code) 唯一
	curByKey := make(map[string]Curriculum, len(ds.Curricula))
	for _, c := range ds.Curricula {
		key := c.Subject + "/" + c.Code
		if c.Subject == "" {
			r.Errors = append(r.Errors, fmt.Sprintf("curriculum %s: 无法确定 subject（目录内需有 kp 文件或 meta.yaml 的 subject 字段）", c.Code))
			continue
		}
		if _, dup := curByKey[key]; dup {
			r.Errors = append(r.Errors, fmt.Sprintf("curriculum %s/%s 重复定义", c.Subject, c.Code))
		}
		curByKey[key] = c
		if c.Synthesized {
			r.Warnings = append(r.Warnings, fmt.Sprintf("curriculum %s/%s: 目录缺 meta.yaml，按默认元信息导入", c.Subject, c.Code))
			continue
		}
		if !curriculumCodePattern.MatchString(c.Code) {
			r.Errors = append(r.Errors, fmt.Sprintf("curriculum %s: code 须为 {学段}-{版本短码}（小写字母，如 junior-bsd）", c.Code))
		}
		if len([]rune(c.Name)) > 50 || len([]rune(c.Publisher)) > 50 {
			r.Errors = append(r.Errors, fmt.Sprintf("curriculum %s: name/publisher 超 50 字", c.Code))
		}
		if c.Stage != "" && c.Stage != curriculumStage(c.Code) {
			r.Errors = append(r.Errors, fmt.Sprintf("curriculum %s: stage %q 与 code 前缀 %q 不一致", c.Code, c.Stage, curriculumStage(c.Code)))
		}
		if !education.ValidStage(c.Stage) {
			r.Errors = append(r.Errors, fmt.Sprintf("curriculum %s: stage 须为 primary / junior / senior", c.Code))
		}
		if err := c.metadata().Validate(c.Stage); err != nil {
			r.Errors = append(r.Errors, fmt.Sprintf("curriculum %s: %v", c.Code, err))
		}
	}

	// 规则 1/2：字段约束 + code 唯一与格式
	for _, p := range points {
		if !codePattern.MatchString(p.Code) {
			r.Errors = append(r.Errors, fmt.Sprintf("point %q: code 格式非法", p.Code))
		}
		if p.Curriculum != "" && p.Track != "" {
			r.Errors = append(r.Errors, fmt.Sprintf("point %s: kp 文件头不能同时声明 curriculum 与 track", p.Code))
		} else if p.Track != "" {
			validateTrackPoint(r, p, trackByCode)
		} else if p.Curriculum == "" {
			r.Errors = append(r.Errors, fmt.Sprintf("point %s: kp 文件头缺 curriculum（竞赛轨道节点用 track）", p.Code))
		} else if c, ok := curByKey[p.Subject+"/"+p.Curriculum]; ok && !c.Synthesized && curriculumCodePattern.MatchString(c.Code) {
			// 有 meta 的版本强制 §5 编码规则：rjb 无版本段，其他版本带字母短码
			if !kpCodeRegexp(p.Subject, curriculumStage(c.Code), curriculumShort(c.Code)).MatchString(p.Code) {
				r.Errors = append(r.Errors, fmt.Sprintf("point %s: code 不符合版本 %s 的编码规则（rjb 为 %s.%s.N.N.N，其他版本为 %s.%s.<版本短码>.N.N.N）",
					p.Code, c.Code, p.Subject, curriculumStage(c.Code), p.Subject, curriculumStage(c.Code)))
			}
		}
		if prev, dup := byCode[p.Code]; dup {
			r.Errors = append(r.Errors, fmt.Sprintf("code %q 重复定义（%q 与 %q）", p.Code, prev.Name, p.Name))
		}
		byCode[p.Code] = p
		if p.Name == "" || len([]rune(p.Name)) > 50 {
			r.Errors = append(r.Errors, fmt.Sprintf("point %s: name 为空或超 50 字", p.Code))
		}
		if p.Level < 1 || p.Level > 3 {
			r.Errors = append(r.Errors, fmt.Sprintf("point %s: level 须在 1~3", p.Code))
		}
		if p.Level >= 2 && p.Parent == "" {
			r.Errors = append(r.Errors, fmt.Sprintf("point %s: level>1 必须有 parent", p.Code))
		}
		if p.Level == 3 {
			// 竞赛轨道节点按竞赛等级组织、不挂年级，由 validateTrackPoint 校验
			if p.Track == "" && len(p.GradeRange) != 2 {
				r.Errors = append(r.Errors, fmt.Sprintf("point %s: level 3 必须有 grade_range [起,止]", p.Code))
			} else if p.Track == "" {
				lo, hi := p.GradeRange[0], p.GradeRange[1]
				if lo < 1 || hi > 12 || lo > hi {
					r.Errors = append(r.Errors, fmt.Sprintf("point %s: grade_range 须为 1..12 内递增的闭区间", p.Code))
				} else if c, ok := curByKey[p.Subject+"/"+p.Curriculum]; ok {
					if min, max, valid := education.GradeBounds(c.Stage); valid && (lo < min || hi > max) {
						r.Errors = append(r.Errors, fmt.Sprintf("point %s: grade_range 不在 %s 学段 %d..%d 内", p.Code, c.Stage, min, max))
					}
					m := c.metadata()
					if m.GradeMin > 0 && m.GradeMax > 0 && (lo < m.GradeMin || hi > m.GradeMax) {
						r.Errors = append(r.Errors, fmt.Sprintf("point %s: grade_range 超出教材适用年级", p.Code))
					}
				}
			}
			if p.Summary == "" {
				r.Errors = append(r.Errors, fmt.Sprintf("point %s: level 3 必须有 summary", p.Code))
			}
			if len([]rune(p.Summary)) > 200 {
				r.Warnings = append(r.Warnings, fmt.Sprintf("point %s: summary 超 200 字", p.Code))
			}
		}
		if len(p.Aliases) > 5 {
			r.Warnings = append(r.Warnings, fmt.Sprintf("point %s: aliases 超 5 个", p.Code))
		}
	}

	// 规则 3/4：parent 引用存在、level 差为 1、树无孤儿
	for _, p := range points {
		if p.Parent == "" {
			continue
		}
		parent, ok := byCode[p.Parent]
		if !ok {
			r.Errors = append(r.Errors, fmt.Sprintf("point %s: parent %q 未定义", p.Code, p.Parent))
			continue
		}
		if parent.Curriculum != p.Curriculum || parent.Track != p.Track || parent.Subject != p.Subject {
			r.Errors = append(r.Errors, fmt.Sprintf("point %s: parent %s 属于另一教材版本或竞赛轨道（%s%s ≠ %s%s）",
				p.Code, p.Parent, parent.Curriculum, parent.Track, p.Curriculum, p.Track))
		}
		if parent.Level != p.Level-1 {
			r.Errors = append(r.Errors, fmt.Sprintf("point %s(level %d): parent %s level=%d，差须为 1",
				p.Code, p.Level, p.Parent, parent.Level))
		}
	}

	// 边校验：规则 5/6 + 来源规范
	type edgeKey struct{ from, to, typ string }
	seen := make(map[edgeKey]struct{})
	prereqDegree := make(map[string]int) // 孤立知识点检测用
	for _, e := range edges {
		fp, okF := byCode[e.From]
		tp, okT := byCode[e.To]
		if !okF || !okT {
			r.Errors = append(r.Errors, fmt.Sprintf("edge %s→%s: 端点未定义", e.From, e.To))
			continue
		}
		if e.From == e.To {
			r.Errors = append(r.Errors, fmt.Sprintf("edge %s: 自环", e.From))
		}
		if e.Type != "PREREQUISITE" && e.Type != "RELATED" && e.Type != "EXTENDS" {
			r.Errors = append(r.Errors, fmt.Sprintf("edge %s→%s: type 非法 %q", e.From, e.To, e.Type))
		}
		if fp.Level != 3 || tp.Level != 3 {
			r.Errors = append(r.Errors, fmt.Sprintf("edge %s→%s: 边只挂 level 3 知识点", e.From, e.To))
		}
		// 竞赛边方向：EXTENDS 只能由课内节点指向轨道节点；轨道节点不能作为课内节点的前置
		if e.Type == "EXTENDS" && (fp.Track != "" || tp.Track != "") && (fp.Track != "" || tp.Track == "") {
			r.Errors = append(r.Errors, fmt.Sprintf("edge %s→%s: 涉及竞赛轨道的 EXTENDS 边只能由课内节点指向轨道节点", e.From, e.To))
		}
		if e.Type == "PREREQUISITE" && fp.Track != "" && tp.Track == "" {
			r.Errors = append(r.Errors, fmt.Sprintf("edge %s→%s: 竞赛轨道节点不能作为课内节点的前置", e.From, e.To))
		}
		k := edgeKey{e.From, e.To, e.Type}
		if _, dup := seen[k]; dup {
			r.Errors = append(r.Errors, fmt.Sprintf("edge %s→%s(%s): 重复", e.From, e.To, e.Type))
		}
		seen[k] = struct{}{}
		if e.Source == "MANUAL" && e.ReviewedBy == "" {
			r.Errors = append(r.Errors, fmt.Sprintf("edge %s→%s: MANUAL 边缺 reviewed_by", e.From, e.To))
		}
		if e.Type == "PREREQUISITE" {
			prereqDegree[e.From]++
			prereqDegree[e.To]++
		}
	}

	validateMappings(r, ds.Mappings, byCode)
	if ds.Coverage != nil {
		r.Errors = append(r.Errors, ReportCoverage(ds).Errors...)
	}

	// 规则 5：PREREQUISITE 防环（拓扑排序）
	if cycle := findPrereqCycle(edges); cycle != nil {
		r.Errors = append(r.Errors, fmt.Sprintf("PREREQUISITE 边成环: %s", strings.Join(cycle, " → ")))
	}

	// 规则 9：孤立 level 3 知识点（无任何前置边关联）
	for _, p := range points {
		if p.Level == 3 && !p.Deprecated && prereqDegree[p.Code] == 0 {
			r.Warnings = append(r.Warnings, fmt.Sprintf("point %s: 孤立知识点（无 PREREQUISITE 边）", p.Code))
		}
	}

	// 单个教材的性能预算不能限制全 K12 目录规模。
	curriculumSizes := make(map[string]int)
	for _, p := range points {
		curriculumSizes[p.Subject+"/"+p.Curriculum+p.Track]++
	}
	for key, count := range curriculumSizes {
		if count > 600 {
			r.Warnings = append(r.Warnings, fmt.Sprintf("教材 %s 知识点总数 %d 超 600 预算", key, count))
		}
	}

	sort.Strings(r.Errors)
	sort.Strings(r.Warnings)
	return r, nil
}

// findPrereqCycle 对 PREREQUISITE 子图做拓扑排序，返回成环节点链（无环返回 nil）。
func findPrereqCycle(edges []Edge) []string {
	indeg := map[string]int{}
	adj := map[string][]string{}
	nodes := map[string]bool{}
	for _, e := range edges {
		if e.Type != "PREREQUISITE" {
			continue
		}
		// 方向：from 是前置 → to 依赖 from，即 from 指向 to
		adj[e.From] = append(adj[e.From], e.To)
		indeg[e.To]++
		nodes[e.From] = true
		nodes[e.To] = true
		if _, ok := indeg[e.From]; !ok {
			indeg[e.From] = 0
		}
	}
	queue := make([]string, 0, len(nodes))
	for n := range nodes {
		if indeg[n] == 0 {
			queue = append(queue, n)
		}
	}
	visited := 0
	for len(queue) > 0 {
		n := queue[0]
		queue = queue[1:]
		visited++
		for _, m := range adj[n] {
			indeg[m]--
			if indeg[m] == 0 {
				queue = append(queue, m)
			}
		}
	}
	if visited == len(nodes) {
		return nil
	}
	remaining := make([]string, 0)
	for n, d := range indeg {
		if d > 0 {
			remaining = append(remaining, n)
		}
	}
	sort.Strings(remaining)
	return remaining
}

// validateMappings 跨版本映射校验：两端存在且为 level 3、非自映射、版本不同（同学科）、
// from 属于所在目录版本、relation/weight 合法、无重复（含反向重复）。
func validateMappings(r *Result, mappings []Mapping, byCode map[string]Point) {
	seen := make(map[string]bool, len(mappings))
	for _, m := range mappings {
		label := fmt.Sprintf("mapping %s→%s", m.From, m.To)
		if m.Curriculum == "" {
			r.Errors = append(r.Errors, label+": mappings.yaml 所在目录缺 meta.yaml，无法确定所属版本")
			continue
		}
		if m.From == m.To {
			r.Errors = append(r.Errors, label+": 自映射")
			continue
		}
		fp, okF := byCode[m.From]
		tp, okT := byCode[m.To]
		if !okF || !okT {
			r.Errors = append(r.Errors, label+": 端点未定义")
			continue
		}
		if fp.Curriculum != m.Curriculum || fp.Subject != m.Subject {
			r.Errors = append(r.Errors, fmt.Sprintf("%s: from 必须属于所在目录的版本 %s", label, m.Curriculum))
		}
		if fp.Subject != tp.Subject {
			r.Errors = append(r.Errors, label+": 两端须同一学科")
		}
		if fp.Curriculum == tp.Curriculum {
			r.Errors = append(r.Errors, label+": 两端须属于不同教材版本")
		}
		if fp.Level != 3 || tp.Level != 3 {
			r.Errors = append(r.Errors, label+": 映射只挂 level 3 知识点")
		}
		if fp.Track != "" || tp.Track != "" {
			r.Errors = append(r.Errors, label+": 映射只连接教材版本知识点，不能连接竞赛轨道节点")
		}
		if m.Relation != "EQUIVALENT" && m.Relation != "PARTIAL" {
			r.Errors = append(r.Errors, fmt.Sprintf("%s: relation 非法 %q（EQUIVALENT / PARTIAL）", label, m.Relation))
		}
		if m.Weight < 0 || m.Weight > 1 { // 0 = 缺省，导入时按 1.0
			r.Errors = append(r.Errors, label+": weight 须在 (0,1]")
		}
		a, b := m.From, m.To
		if a > b {
			a, b = b, a
		}
		if seen[a+"|"+b] {
			r.Errors = append(r.Errors, label+": 重复（映射按对称处理，A→B 与 B→A 视为同一条）")
		}
		seen[a+"|"+b] = true
	}
}

// validateTracks 竞赛轨道元信息校验：code 全局唯一且格式合法、名称长度、等级与审核元信息。
func validateTracks(r *Result, tracks []Track) map[string]Track {
	byCode := make(map[string]Track, len(tracks))
	for _, t := range tracks {
		label := "track " + t.Code
		if t.Subject == "" {
			r.Errors = append(r.Errors, label+": 无法确定 subject（目录内需有 kp 文件或 meta.yaml 的 subject 字段）")
			continue
		}
		if _, dup := byCode[t.Code]; dup {
			r.Errors = append(r.Errors, label+": 重复定义")
		}
		byCode[t.Code] = t
		if len(t.Code) > maxTrackCodeLength || !trackCodePattern.MatchString(t.Code) {
			r.Errors = append(r.Errors, fmt.Sprintf("%s: code 须为小写字母加连字符段（如 math-olympiad），且不超过 %d 字符", label, maxTrackCodeLength))
		}
		if strings.TrimSpace(t.Name) == "" || len([]rune(t.Name)) > 50 {
			r.Errors = append(r.Errors, label+": name 为空或超 50 字")
		}
		if err := competition.ValidateLevels(t.Levels); err != nil {
			r.Errors = append(r.Errors, fmt.Sprintf("%s: %v", label, err))
		}
		if err := t.metadata().Validate(); err != nil {
			r.Errors = append(r.Errors, fmt.Sprintf("%s: %v", label, err))
		}
	}
	return byCode
}

// validateTrackPoint 竞赛轨道节点：所属轨道存在且同学科、编码规则、第 3 级须有竞赛等级且不挂年级。
func validateTrackPoint(r *Result, p Point, tracks map[string]Track) {
	t, ok := tracks[p.Track]
	if !ok {
		r.Errors = append(r.Errors, fmt.Sprintf("point %s: 竞赛轨道 %s 未定义（目录需有声明 track 的 meta.yaml）", p.Code, p.Track))
		return
	}
	if t.Subject != p.Subject {
		r.Errors = append(r.Errors, fmt.Sprintf("point %s: 学科 %s 与轨道 %s 的学科 %s 不一致", p.Code, p.Subject, t.Code, t.Subject))
	}
	if len(p.Code) > maxPointCodeLength {
		r.Errors = append(r.Errors, fmt.Sprintf("point %s: code 超过 %d 字符", p.Code, maxPointCodeLength))
	}
	if !trackPointCodeRegexp(p.Subject, t.Code).MatchString(p.Code) {
		r.Errors = append(r.Errors, fmt.Sprintf("point %s: code 不符合轨道 %s 的编码规则（%s.comp.%s.N.N.N）",
			p.Code, t.Code, p.Subject, strings.ReplaceAll(t.Code, "-", "")))
	}
	if p.Level != 3 {
		if p.CompetitionLevel != "" {
			r.Errors = append(r.Errors, fmt.Sprintf("point %s: 只有 level 3 节点可声明 competition_level", p.Code))
		}
		return
	}
	if _, ok := competition.FindLevel(t.Levels, p.CompetitionLevel); !ok {
		r.Errors = append(r.Errors, fmt.Sprintf("point %s: level 3 必须有轨道 %s 中定义的 competition_level（当前 %q）", p.Code, t.Code, p.CompetitionLevel))
	}
	if len(p.GradeRange) != 0 {
		r.Errors = append(r.Errors, fmt.Sprintf("point %s: 竞赛轨道节点不挂 grade_range", p.Code))
	}
}

// validateTags 竞赛标签词表：code 与 facet 一致且唯一、(facet, subject, name) 唯一、学段与年份合法。
func validateTags(r *Result, tags []CompetitionTag, tracks map[string]Track) {
	codes := make(map[string]bool, len(tags))
	names := make(map[string]bool, len(tags))
	for _, tag := range tags {
		label := "tag " + tag.Code
		if !competition.ValidTagCode(tag.Code, tag.Facet) {
			r.Errors = append(r.Errors, label+": code 须为 {facet}.{学科短码}.{名称}（小写字母、数字、连字符，≤60 字符），facet 为 contest / topic 且与前缀一致")
		}
		if codes[tag.Code] {
			r.Errors = append(r.Errors, label+": 重复定义")
		}
		codes[tag.Code] = true
		if tag.Subject == "" {
			r.Errors = append(r.Errors, label+": 缺 subject")
		}
		if strings.TrimSpace(tag.Name) == "" || len([]rune(tag.Name)) > 20 {
			r.Errors = append(r.Errors, label+": name 为空或超 20 字")
		}
		nameKey := tag.Facet + "/" + tag.Subject + "/" + tag.Name
		if names[nameKey] {
			r.Errors = append(r.Errors, label+": 同学科同类标签名称重复")
		}
		names[nameKey] = true
		if len([]rune(tag.Organizer)) > 100 {
			r.Errors = append(r.Errors, label+": organizer 超 100 字")
		}
		if !competition.ValidStages(tag.Stages) {
			r.Errors = append(r.Errors, label+": stages 须为 1~3 个不重复的 primary / junior / senior")
		}
		if len(tag.WhitelistYears) > 50 {
			r.Errors = append(r.Errors, label+": whitelist_years 超 50 个")
		}
		years := make(map[int]bool, len(tag.WhitelistYears))
		for _, y := range tag.WhitelistYears {
			if y < 2000 || y > 2100 || years[y] {
				r.Errors = append(r.Errors, fmt.Sprintf("%s: whitelist_years 年份 %d 非法或重复", label, y))
			}
			years[y] = true
		}
		switch tag.visibility() {
		case "visible", "hidden", "disabled":
		default:
			r.Errors = append(r.Errors, fmt.Sprintf("%s: visibility 非法 %q（visible / hidden / disabled）", label, tag.Visibility))
		}
		if tag.Track != "" {
			t, ok := tracks[tag.Track]
			if !ok {
				r.Errors = append(r.Errors, fmt.Sprintf("%s: 竞赛轨道 %s 未定义", label, tag.Track))
			} else if t.Subject != tag.Subject {
				r.Errors = append(r.Errors, fmt.Sprintf("%s: 学科与轨道 %s 不一致", label, tag.Track))
			}
		}
	}
}
