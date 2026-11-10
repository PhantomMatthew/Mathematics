// 种子数据与数据库的 diff / apply（SEED_FORMAT.md §7 导入管线）。
// 对齐规则：知识点按 code upsert，边按 (from,to,type) upsert；
// apply 单事务执行、失败整体回滚，有实际变更时 catalog_meta.version + 1（触发客户端 catalog 域重同步）。
package seed

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"reflect"
	"sort"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/phantommatthew/mathematics/pkg/competition"
	course "github.com/phantommatthew/mathematics/pkg/curriculum"
)

// queryer 让 diff/apply 内部逻辑同时接受连接池与事务。
type queryer interface {
	Exec(ctx context.Context, sql string, args ...any) (pgconn.CommandTag, error)
	Query(ctx context.Context, sql string, args ...any) (pgx.Rows, error)
	QueryRow(ctx context.Context, sql string, args ...any) pgx.Row
}

// dbPoint 库中知识点快照（仅 code 非空的行参与种子对齐）。
type dbPoint struct {
	ID         int64
	Code       string
	SubjectID  int16
	ParentID   *int64
	Name       string
	Level      int16
	GradeLo    *int32
	GradeHi    *int32 // int4range 上界为开区间，读库时已 -1 还原闭区间语义
	Summary    string
	Detail     Detail
	SortOrder  int32
	Deprecated bool
	Curriculum string // 所属教材版本 code（curriculum_id 未回填时为空）
	Track      string // 所属竞赛轨道 code（非轨道节点为空）

	CompetitionLevel string
}

// dbTrack 库中竞赛轨道快照（全表，按 code 对齐）。
type dbTrack struct {
	ID         int16
	SubjectID  int16
	Code       string
	Name       string
	Levels     []byte
	Metadata   []byte
	SortOrder  int32
	Deprecated bool
}

// dbTag 库中竞赛标签快照（全表，按 code 对齐；origin=proposal 的标签不受种子管理）。
type dbTag struct {
	ID             int32
	Code           string
	Facet          string
	SubjectID      int16
	Track          string
	Name           string
	Organizer      string
	Stages         []string
	WhitelistYears []int16
	Visibility     string
	Origin         string
	SortOrder      int32
	Deprecated     bool
}

// dbCurriculum 库中教材版本快照。
type dbCurriculum struct {
	ID         int16
	SubjectID  int16
	Code       string
	Name       string
	Publisher  string
	Stage      string
	SortOrder  int32
	Deprecated bool
	Metadata   []byte
}

// dbMapping 库中跨版本映射快照（只存一个方向；与种子按无序对对齐）。
type dbMapping struct {
	ID       int64
	From, To string
	Relation string
	Weight   float32
}

// dbEdge 库中边快照（两端已 JOIN 出 code，与种子 (from,to,type) 对齐）。
type dbEdge struct {
	ID          int64
	From, To    string
	Type        string
	Weight      float32
	Source      string
	Reviewed    bool
	ReviewedBy  string
	Competition bool // 任一端点为竞赛轨道节点（变更日志记为 competition_edge）
}

// dbState diff 范围内的库中状态（范围 = 数据集涉及的 subject；轨道与标签为全表）。
type dbState struct {
	points    []dbPoint
	edges     []dbEdge
	byCode    map[string]dbPoint
	edgeByKey map[string]dbEdge
	curricula map[string]dbCurriculum // key = curriculumKey(subjectID, code)
	mappings  map[string]dbMapping    // key = mappingKey(a, b)（无序对）
	tracks    map[string]dbTrack      // key = code
	tags      map[string]dbTag        // key = code
}

// pointEntityType 轨道节点与课内知识点在 catalog 中是不同实体类型（旧客户端忽略前者）。
func pointEntityType(track bool) string {
	if track {
		return "competition_node"
	}
	return "knowledge_point"
}

func edgeEntityType(competitionEdge bool) string {
	if competitionEdge {
		return "competition_edge"
	}
	return "knowledge_edge"
}

func curriculumKey(subjectID int16, code string) string { return fmt.Sprintf("%d/%s", subjectID, code) }

// mappingKey 映射按对称处理：A→B 与 B→A 是同一条。
func mappingKey(a, b string) string {
	if a > b {
		a, b = b, a
	}
	return a + "|" + b
}

func mappingWeight(w float64) float32 {
	if w == 0 {
		return 1
	}
	return float32(w)
}

// Change 单条差异。Details 仅「变更」类有字段级说明。
type Change struct {
	Key     string // 知识点 code，或边 from→to(type)
	Label   string // 可读名称（知识点 name / 边备注）
	Details []string
}

// DiffResult diff 报告。「仅库中存在」默认不会被 apply 删除（--prune 才删）。
type DiffResult struct {
	AddedPoints   []Change
	ChangedPoints []Change
	OrphanPoints  []Change // 仅库中存在
	AddedEdges    []Change
	ChangedEdges  []Change
	OrphanEdges   []Change
	CleanPoints   int
	CleanEdges    int

	AddedCurricula   []Change
	ChangedCurricula []Change
	AddedMappings    []Change
	ChangedMappings  []Change
	OrphanMappings   []Change
	CleanCurricula   int
	CleanMappings    int

	AddedTracks   []Change
	ChangedTracks []Change
	CleanTracks   int
	AddedTags     []Change
	ChangedTags   []Change
	OrphanTags    []Change // 仅库中存在的种子标签（apply --prune 只标记弃用）
	CleanTags     int
}

// Clean 表示种子与库完全一致。
func (d *DiffResult) Clean() bool {
	return len(d.AddedPoints)+len(d.ChangedPoints)+len(d.OrphanPoints)+
		len(d.AddedEdges)+len(d.ChangedEdges)+len(d.OrphanEdges)+
		len(d.AddedCurricula)+len(d.ChangedCurricula)+
		len(d.AddedMappings)+len(d.ChangedMappings)+len(d.OrphanMappings)+
		len(d.AddedTracks)+len(d.ChangedTracks)+
		len(d.AddedTags)+len(d.ChangedTags)+len(d.OrphanTags) == 0
}

// Report 渲染 diff 报告（仅报告，不写库）。
func (d *DiffResult) Report() string {
	var b strings.Builder
	section := func(title, mark string, items []Change) {
		fmt.Fprintf(&b, "%s (%d):\n", title, len(items))
		for _, c := range items {
			fmt.Fprintf(&b, "  %s %s %s\n", mark, c.Key, c.Label)
			for _, det := range c.Details {
				fmt.Fprintf(&b, "      %s\n", det)
			}
		}
	}
	section("新增教材版本", "+", d.AddedCurricula)
	section("变更教材版本", "~", d.ChangedCurricula)
	section("新增竞赛轨道", "+", d.AddedTracks)
	section("变更竞赛轨道", "~", d.ChangedTracks)
	section("新增知识点", "+", d.AddedPoints)
	section("变更知识点", "~", d.ChangedPoints)
	section("仅库中存在的知识点（apply --prune 才删除）", "?", d.OrphanPoints)
	section("新增边", "+", d.AddedEdges)
	section("变更边", "~", d.ChangedEdges)
	section("仅库中存在的边（apply --prune 才删除）", "?", d.OrphanEdges)
	section("新增跨版本映射", "+", d.AddedMappings)
	section("变更跨版本映射", "~", d.ChangedMappings)
	section("仅库中存在的跨版本映射（apply --prune 才删除）", "?", d.OrphanMappings)
	section("新增竞赛标签", "+", d.AddedTags)
	section("变更竞赛标签", "~", d.ChangedTags)
	section("仅库中存在的种子竞赛标签（apply --prune 只标记弃用）", "?", d.OrphanTags)
	fmt.Fprintf(&b, "一致：教材版本 %d、竞赛轨道 %d、知识点 %d、边 %d、映射 %d、竞赛标签 %d\n",
		d.CleanCurricula, d.CleanTracks, d.CleanPoints, d.CleanEdges, d.CleanMappings, d.CleanTags)
	if d.Clean() {
		b.WriteString("CLEAN: 种子与数据库一致\n")
	}
	return b.String()
}

// ApplySummary apply 写库汇总。
type ApplySummary struct {
	PointsAdded, PointsUpdated, PointsDeleted, PointsSkipped int
	EdgesAdded, EdgesUpdated, EdgesDeleted, EdgesSkipped     int
	CurriculaAdded, CurriculaUpdated                         int
	MappingsAdded, MappingsUpdated, MappingsDeleted          int
	MappingsSkipped                                          int
	TracksAdded, TracksUpdated                               int
	TagsAdded, TagsUpdated, TagsDeprecated, TagsSkipped      int // 标签不属于 catalog，不推进版本
	VersionBumped                                            bool
	Version                                                  int64
	ChangesLogged                                            int   // 写入 catalog_changes 的变更行数（增量 diff 数据源）
	LogPruned                                                int64 // 本次裁剪掉的变更日志行数（保留最近 K 个版本）
}

// catalogChange 一条 catalog 变更日志（entity_id 以 int64 收集，落库为十进制字符串）。
type catalogChange struct {
	entityType string // subject / curriculum / knowledge_point / knowledge_edge / kp_mapping / competition_track / competition_node / competition_edge
	entityID   int64
	op         string // upsert / delete
}

func edgeKey(from, to, typ string) string { return from + "→" + to + "(" + typ + ")" }

// Diff 对比种子与数据库当前内容（只读）。
func Diff(ctx context.Context, pool *pgxpool.Pool, ds *Dataset, createSubject ...bool) (*DiffResult, error) {
	subjectIDs, _, err := resolveSubjects(ctx, pool, ds, len(createSubject) > 0 && createSubject[0])
	if err != nil {
		return nil, err
	}
	st, err := loadDBState(ctx, pool, subjectIDs)
	if err != nil {
		return nil, err
	}
	return diffState(ds, st, subjectIDs), nil
}

// Apply 幂等导入：单事务 upsert 知识点与边，prune 时才删除「仅库中存在」的行，
// 有实际变更才推进 catalog_meta.version（重复 apply 结果一致、版本不空转）。
// 变更（含 --create-subject 新建的学科）同事务记入 catalog_changes（按新版本号分组），
// 供 knowledge-svc catalog 域增量 diff 下发（SYNC_PROTOCOL.md §5.3）；提交后裁剪日志。
func Apply(ctx context.Context, pool *pgxpool.Pool, ds *Dataset, prune bool, createSubject ...bool) (*ApplySummary, error) {
	tx, err := pool.Begin(ctx)
	if err != nil {
		return nil, fmt.Errorf("begin tx: %w", err)
	}
	defer tx.Rollback(ctx) // 提交后为 no-op

	subjectIDs, createdSubjects, err := resolveSubjects(ctx, tx, ds, len(createSubject) > 0 && createSubject[0])
	if err != nil {
		return nil, err
	}
	st, err := loadDBState(ctx, tx, subjectIDs)
	if err != nil {
		return nil, err
	}
	diff := diffState(ds, st, subjectIDs)
	sum := &ApplySummary{}
	var changes []catalogChange
	for _, id := range createdSubjects {
		changes = append(changes, catalogChange{"subject", int64(id), "upsert"})
	}

	// 教材版本先于知识点 upsert（知识点引用 curriculum_id）
	dirtyCurricula := make(map[string]bool, len(diff.AddedCurricula)+len(diff.ChangedCurricula))
	for _, c := range diff.AddedCurricula {
		dirtyCurricula[c.Key] = true
	}
	for _, c := range diff.ChangedCurricula {
		dirtyCurricula[c.Key] = true
	}
	curIDs := make(map[string]int16, len(ds.Curricula)) // key = curriculumKey(subjectID, code)
	for _, c := range ds.Curricula {
		key := curriculumKey(subjectIDs[c.Subject], c.Code)
		if dbc, ok := st.curricula[key]; ok {
			curIDs[key] = dbc.ID
		}
		if !dirtyCurricula[c.Subject+"/"+c.Code] {
			continue
		}
		var id int16
		metadata, err := json.Marshal(c.metadata())
		if err != nil {
			return nil, fmt.Errorf("curriculum metadata: %w", err)
		}
		if err := tx.QueryRow(ctx, `
			INSERT INTO curricula (subject_id, code, name, publisher, stage, sort_order, deprecated, metadata)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8)
			ON CONFLICT (subject_id, code) DO UPDATE SET
				name       = EXCLUDED.name,
				publisher  = EXCLUDED.publisher,
				stage      = EXCLUDED.stage,
				sort_order = EXCLUDED.sort_order,
				deprecated = EXCLUDED.deprecated,
				metadata   = EXCLUDED.metadata
			RETURNING id`,
			subjectIDs[c.Subject], c.Code, c.Name, c.Publisher, c.Stage, c.SortOrder, c.Deprecated, metadata,
		).Scan(&id); err != nil {
			return nil, fmt.Errorf("upsert curriculum %s/%s（需先应用迁移 000023_curricula 与 000033_curriculum_metadata）: %w", c.Subject, c.Code, err)
		}
		curIDs[key] = id
		changes = append(changes, catalogChange{"curriculum", int64(id), "upsert"})
		if _, existed := st.curricula[key]; existed {
			sum.CurriculaUpdated++
		} else {
			sum.CurriculaAdded++
		}
	}

	// 竞赛轨道同样先于知识点 upsert（轨道节点引用 track_id）
	dirtyTracks := make(map[string]bool, len(diff.AddedTracks)+len(diff.ChangedTracks))
	for _, c := range diff.AddedTracks {
		dirtyTracks[c.Key] = true
	}
	for _, c := range diff.ChangedTracks {
		dirtyTracks[c.Key] = true
	}
	trackIDs := make(map[string]int16, len(ds.Tracks)) // key = track code
	for _, t := range ds.Tracks {
		if dbt, ok := st.tracks[t.Code]; ok {
			trackIDs[t.Code] = dbt.ID
		}
		if !dirtyTracks[t.Code] {
			continue
		}
		levels, err := json.Marshal(t.Levels)
		if err != nil {
			return nil, fmt.Errorf("track %s levels: %w", t.Code, err)
		}
		metadata, err := json.Marshal(t.metadata())
		if err != nil {
			return nil, fmt.Errorf("track %s metadata: %w", t.Code, err)
		}
		var id int16
		if err := tx.QueryRow(ctx, `
			INSERT INTO competition_tracks (subject_id, code, name, levels, metadata, sort_order, deprecated)
			VALUES ($1, $2, $3, $4, $5, $6, $7)
			ON CONFLICT (code) DO UPDATE SET
				subject_id = EXCLUDED.subject_id,
				name       = EXCLUDED.name,
				levels     = EXCLUDED.levels,
				metadata   = EXCLUDED.metadata,
				sort_order = EXCLUDED.sort_order,
				deprecated = EXCLUDED.deprecated
			RETURNING id`,
			subjectIDs[t.Subject], t.Code, t.Name, levels, metadata, t.SortOrder, t.Deprecated,
		).Scan(&id); err != nil {
			return nil, fmt.Errorf("upsert track %s（需先应用迁移 000049_competition_tracks）: %w", t.Code, err)
		}
		trackIDs[t.Code] = id
		changes = append(changes, catalogChange{"competition_track", int64(id), "upsert"})
		if _, existed := st.tracks[t.Code]; existed {
			sum.TracksUpdated++
		} else {
			sum.TracksAdded++
		}
	}

	// 需写入的 code（新增或变更；一致的直接跳过，避免无意义重写）
	dirtyPoints := make(map[string]bool, len(diff.AddedPoints)+len(diff.ChangedPoints))
	for _, c := range diff.AddedPoints {
		dirtyPoints[c.Key] = true
	}
	for _, c := range diff.ChangedPoints {
		dirtyPoints[c.Key] = true
	}

	codeToID := make(map[string]int64, len(st.points)+len(ds.Points))
	for _, dp := range st.points {
		codeToID[dp.Code] = dp.ID
	}

	// level 升序 upsert，保证父节点先于子节点入库
	ordered := append([]Point(nil), ds.Points...)
	sort.SliceStable(ordered, func(i, j int) bool { return ordered[i].Level < ordered[j].Level })
	for _, p := range ordered {
		if !dirtyPoints[p.Code] {
			sum.PointsSkipped++
			continue
		}
		var parentID *int64
		if p.Parent != "" {
			id, ok := codeToID[p.Parent]
			if !ok {
				return nil, fmt.Errorf("point %s: parent %q 未入库", p.Code, p.Parent)
			}
			parentID = &id
		}
		// int4range 上界开区间：闭区间 [起,止] 存为 [起,止+1)
		var gradeRange any
		if len(p.GradeRange) == 2 {
			gradeRange = fmt.Sprintf("[%d,%d)", p.GradeRange[0], p.GradeRange[1]+1)
		}
		var detail any
		if len(p.Detail.Formulas)+len(p.Detail.Examples) > 0 {
			raw, err := json.Marshal(p.Detail)
			if err != nil {
				return nil, fmt.Errorf("point %s: marshal detail: %w", p.Code, err)
			}
			detail = string(raw)
		}
		var summary any
		if p.Summary != "" {
			summary = p.Summary
		}
		var curriculumID *int16 // 文件头未声明版本时保持库中原值
		if id, ok := curIDs[curriculumKey(subjectIDs[p.Subject], p.Curriculum)]; ok {
			curriculumID = &id
		}
		var trackID *int16
		if p.Track != "" {
			id, ok := trackIDs[p.Track]
			if !ok {
				return nil, fmt.Errorf("point %s: 竞赛轨道 %q 未入库", p.Code, p.Track)
			}
			trackID = &id
		}
		_, existed := st.byCode[p.Code]
		var id int64
		err := tx.QueryRow(ctx, `
			INSERT INTO knowledge_points (code, subject_id, parent_id, name, level, grade_range, summary, detail, sort_order, deprecated, curriculum_id, track_id, competition_level)
			VALUES ($1, $2, $3, $4, $5, $6::int4range, $7, $8, $9, $10, $11, $12, NULLIF($13, ''))
			ON CONFLICT (code) DO UPDATE SET
				curriculum_id = CASE WHEN EXCLUDED.track_id IS NOT NULL THEN NULL
				                     ELSE COALESCE(EXCLUDED.curriculum_id, knowledge_points.curriculum_id) END,
				track_id    = EXCLUDED.track_id,
				competition_level = EXCLUDED.competition_level,
				subject_id  = EXCLUDED.subject_id,
				parent_id   = EXCLUDED.parent_id,
				name        = EXCLUDED.name,
				level       = EXCLUDED.level,
				grade_range = EXCLUDED.grade_range,
				summary     = EXCLUDED.summary,
				detail      = EXCLUDED.detail,
				sort_order  = EXCLUDED.sort_order,
				deprecated  = EXCLUDED.deprecated
			RETURNING id`,
			p.Code, subjectIDs[p.Subject], parentID, p.Name, p.Level,
			gradeRange, summary, detail, p.SortOrder, p.Deprecated, curriculumID, trackID, p.CompetitionLevel,
		).Scan(&id)
		if err != nil {
			return nil, fmt.Errorf("upsert point %s: %w", p.Code, err)
		}
		codeToID[p.Code] = id
		changes = append(changes, catalogChange{pointEntityType(p.Track != ""), id, "upsert"})
		if existed {
			sum.PointsUpdated++
		} else {
			sum.PointsAdded++
		}
	}

	// 边 upsert（source=LLM_SUGGESTED 导入为 reviewed=false，客户端过滤，SEED_FORMAT.md §4）
	dirtyEdges := make(map[string]bool, len(diff.AddedEdges)+len(diff.ChangedEdges))
	for _, c := range diff.AddedEdges {
		dirtyEdges[c.Key] = true
	}
	for _, c := range diff.ChangedEdges {
		dirtyEdges[c.Key] = true
	}
	trackPointCodes := make(map[string]bool)
	for _, p := range ds.Points {
		if p.Track != "" {
			trackPointCodes[p.Code] = true
		}
	}
	for _, e := range ds.Edges {
		key := edgeKey(e.From, e.To, e.Type)
		if !dirtyEdges[key] {
			sum.EdgesSkipped++
			continue
		}
		fromID, ok := codeToID[e.From]
		if !ok {
			return nil, fmt.Errorf("edge %s: from %q 未入库", key, e.From)
		}
		toID, ok := codeToID[e.To]
		if !ok {
			return nil, fmt.Errorf("edge %s: to %q 未入库", key, e.To)
		}
		_, existed := st.edgeByKey[key]
		var edgeID int64
		if err := tx.QueryRow(ctx, `
			INSERT INTO knowledge_edges (from_kp, to_kp, type, weight, source, reviewed, reviewed_by)
			VALUES ($1, $2, $3::kp_edge_type, $4, $5, $6, NULLIF($7, ''))
			ON CONFLICT (from_kp, to_kp, type) DO UPDATE SET
				weight      = EXCLUDED.weight,
				source      = EXCLUDED.source,
				reviewed    = EXCLUDED.reviewed,
				reviewed_by = EXCLUDED.reviewed_by
			RETURNING id`,
			fromID, toID, e.Type, float32(e.Weight), e.Source, edgeReviewed(e), e.ReviewedBy,
		).Scan(&edgeID); err != nil {
			return nil, fmt.Errorf("upsert edge %s: %w", key, err)
		}
		changes = append(changes, catalogChange{edgeEntityType(trackPointCodes[e.From] || trackPointCodes[e.To]), edgeID, "upsert"})
		if existed {
			sum.EdgesUpdated++
		} else {
			sum.EdgesAdded++
		}
	}

	// 跨版本映射 upsert：按无序对对齐，库中已存在的保持原方向原地更新
	dirtyMappings := make(map[string]bool, len(diff.AddedMappings)+len(diff.ChangedMappings))
	for _, c := range diff.AddedMappings {
		dirtyMappings[c.Key] = true
	}
	for _, c := range diff.ChangedMappings {
		dirtyMappings[c.Key] = true
	}
	for _, m := range ds.Mappings {
		key := mappingKey(m.From, m.To)
		if !dirtyMappings[key] {
			sum.MappingsSkipped++
			continue
		}
		fromID, ok := codeToID[m.From]
		if !ok {
			return nil, fmt.Errorf("mapping %s→%s: from 未入库", m.From, m.To)
		}
		toID, ok := codeToID[m.To]
		if !ok {
			return nil, fmt.Errorf("mapping %s→%s: to 未入库", m.From, m.To)
		}
		var mappingID int64
		if dm, existed := st.mappings[key]; existed {
			if _, err := tx.Exec(ctx, `UPDATE kp_mappings SET relation = $2, weight = $3 WHERE id = $1`,
				dm.ID, m.Relation, mappingWeight(m.Weight)); err != nil {
				return nil, fmt.Errorf("update mapping %s→%s: %w", m.From, m.To, err)
			}
			mappingID = dm.ID
			sum.MappingsUpdated++
		} else {
			if err := tx.QueryRow(ctx, `
				INSERT INTO kp_mappings (from_kp, to_kp, relation, weight) VALUES ($1, $2, $3, $4)
				ON CONFLICT (from_kp, to_kp) DO UPDATE SET relation = EXCLUDED.relation, weight = EXCLUDED.weight
				RETURNING id`, fromID, toID, m.Relation, mappingWeight(m.Weight)).Scan(&mappingID); err != nil {
				return nil, fmt.Errorf("insert mapping %s→%s（需先应用迁移 000023_curricula）: %w", m.From, m.To, err)
			}
			sum.MappingsAdded++
		}
		changes = append(changes, catalogChange{"kp_mapping", mappingID, "upsert"})
	}

	// 竞赛标签 upsert：不属于 catalog（经 mistake-svc 镜像为系统标签下发），不写变更日志
	dirtyTags := make(map[string]bool, len(diff.AddedTags)+len(diff.ChangedTags))
	for _, c := range diff.AddedTags {
		dirtyTags[c.Key] = true
	}
	for _, c := range diff.ChangedTags {
		dirtyTags[c.Key] = true
	}
	for _, tag := range ds.Tags {
		if !dirtyTags[tag.Code] {
			sum.TagsSkipped++
			continue
		}
		dbt, existed := st.tags[tag.Code]
		if existed && dbt.Origin != "seed" {
			return nil, fmt.Errorf("tag %s: 库中同 code 标签来自内容审核提议（origin=%s），种子不能覆盖", tag.Code, dbt.Origin)
		}
		var trackID *int16
		if tag.Track != "" {
			id, ok := trackIDs[tag.Track]
			if !ok {
				return nil, fmt.Errorf("tag %s: 竞赛轨道 %q 未入库", tag.Code, tag.Track)
			}
			trackID = &id
		}
		years := make([]int16, 0, len(tag.WhitelistYears))
		for _, y := range tag.WhitelistYears {
			years = append(years, int16(y))
		}
		if _, err := tx.Exec(ctx, `
			INSERT INTO competition_tags (code, facet, subject_id, track_id, name, organizer, stages, whitelist_years, visibility, origin, sort_order, deprecated)
			VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, 'seed', $10, $11)
			ON CONFLICT (code) DO UPDATE SET
				facet           = EXCLUDED.facet,
				subject_id      = EXCLUDED.subject_id,
				track_id        = EXCLUDED.track_id,
				name            = EXCLUDED.name,
				organizer       = EXCLUDED.organizer,
				stages          = EXCLUDED.stages,
				whitelist_years = EXCLUDED.whitelist_years,
				visibility      = EXCLUDED.visibility,
				sort_order      = EXCLUDED.sort_order,
				deprecated      = EXCLUDED.deprecated`,
			tag.Code, tag.Facet, subjectIDs[tag.Subject], trackID, tag.Name, tag.Organizer,
			tag.Stages, years, tag.visibility(), tag.SortOrder, tag.Deprecated,
		); err != nil {
			return nil, fmt.Errorf("upsert tag %s（需先应用迁移 000049_competition_tracks）: %w", tag.Code, err)
		}
		if existed {
			sum.TagsUpdated++
		} else {
			sum.TagsAdded++
		}
	}

	// --prune：删除「仅库中存在」的边与知识点（默认保留，防误清库）；种子标签只标记弃用
	if prune {
		for _, c := range diff.OrphanTags {
			if _, err := tx.Exec(ctx,
				`UPDATE competition_tags SET deprecated = true WHERE id = $1 AND origin = 'seed'`, st.tags[c.Key].ID); err != nil {
				return nil, fmt.Errorf("deprecate tag %s: %w", c.Key, err)
			}
			sum.TagsDeprecated++
		}
		seedMappingKeys := make(map[string]bool, len(ds.Mappings))
		for _, m := range ds.Mappings {
			seedMappingKeys[mappingKey(m.From, m.To)] = true
		}
		prunedMappingIDs := map[int64]bool{}
		for key, dm := range st.mappings {
			if seedMappingKeys[key] {
				continue
			}
			if _, err := tx.Exec(ctx, `DELETE FROM kp_mappings WHERE id = $1`, dm.ID); err != nil {
				return nil, fmt.Errorf("prune mapping %s→%s: %w", dm.From, dm.To, err)
			}
			prunedMappingIDs[dm.ID] = true
			changes = append(changes, catalogChange{"kp_mapping", dm.ID, "delete"})
			sum.MappingsDeleted++
		}
		seedEdgeKeys := make(map[string]bool, len(ds.Edges))
		for _, e := range ds.Edges {
			seedEdgeKeys[edgeKey(e.From, e.To, e.Type)] = true
		}
		prunedEdgeIDs := map[int64]bool{}
		for _, de := range st.edges {
			if seedEdgeKeys[edgeKey(de.From, de.To, de.Type)] {
				continue
			}
			if _, err := tx.Exec(ctx, `DELETE FROM knowledge_edges WHERE id = $1`, de.ID); err != nil {
				return nil, fmt.Errorf("prune edge %s→%s(%s): %w", de.From, de.To, de.Type, err)
			}
			prunedEdgeIDs[de.ID] = true
			changes = append(changes, catalogChange{edgeEntityType(de.Competition), de.ID, "delete"})
			sum.EdgesDeleted++
		}
		var orphanIDs []int64
		for _, c := range diff.OrphanPoints {
			orphanIDs = append(orphanIDs, st.byCode[c.Key].ID)
		}
		if len(orphanIDs) > 0 {
			// 先清引用这些点的边（含 diff 范围外指向它们的边），再删点
			edgeRows, err := tx.Query(ctx,
				`DELETE FROM knowledge_edges e WHERE e.from_kp = ANY($1) OR e.to_kp = ANY($1)
				 RETURNING e.id, EXISTS (SELECT 1 FROM knowledge_points k
				                         WHERE k.id IN (e.from_kp, e.to_kp) AND k.track_id IS NOT NULL)`, orphanIDs)
			if err != nil {
				return nil, fmt.Errorf("prune edges of orphan points: %w", err)
			}
			for edgeRows.Next() {
				var eid int64
				var competitionEdge bool
				if err := edgeRows.Scan(&eid, &competitionEdge); err != nil {
					edgeRows.Close()
					return nil, fmt.Errorf("scan pruned edge id: %w", err)
				}
				if !prunedEdgeIDs[eid] {
					changes = append(changes, catalogChange{edgeEntityType(competitionEdge), eid, "delete"})
				}
			}
			edgeRows.Close()
			if err := edgeRows.Err(); err != nil {
				return nil, fmt.Errorf("prune edges of orphan points: %w", err)
			}
			mappingRows, err := tx.Query(ctx,
				`DELETE FROM kp_mappings WHERE from_kp = ANY($1) OR to_kp = ANY($1) RETURNING id`, orphanIDs)
			if err != nil {
				return nil, fmt.Errorf("prune mappings of orphan points: %w", err)
			}
			for mappingRows.Next() {
				var mid int64
				if err := mappingRows.Scan(&mid); err != nil {
					mappingRows.Close()
					return nil, fmt.Errorf("scan pruned mapping id: %w", err)
				}
				if !prunedMappingIDs[mid] {
					changes = append(changes, catalogChange{"kp_mapping", mid, "delete"})
					sum.MappingsDeleted++
				}
			}
			mappingRows.Close()
			if err := mappingRows.Err(); err != nil {
				return nil, fmt.Errorf("prune mappings of orphan points: %w", err)
			}
			if _, err := tx.Exec(ctx,
				`DELETE FROM knowledge_points WHERE id = ANY($1)`, orphanIDs); err != nil {
				return nil, fmt.Errorf("prune points: %w", err)
			}
			for _, c := range diff.OrphanPoints {
				changes = append(changes, catalogChange{pointEntityType(st.byCode[c.Key].Track != ""), st.byCode[c.Key].ID, "delete"})
			}
			sum.PointsDeleted = len(orphanIDs)
		}
	}

	// 有实际变更才推进 catalog 版本（SYNC_PROTOCOL.md §5.3：客户端按版本比对拉取）
	writes := sum.PointsAdded + sum.PointsUpdated + sum.PointsDeleted +
		sum.EdgesAdded + sum.EdgesUpdated + sum.EdgesDeleted +
		sum.CurriculaAdded + sum.CurriculaUpdated +
		sum.MappingsAdded + sum.MappingsUpdated + sum.MappingsDeleted +
		sum.TracksAdded + sum.TracksUpdated
	if writes > 0 {
		if _, err := tx.Exec(ctx,
			`INSERT INTO catalog_meta (id, version) VALUES (1, 1) ON CONFLICT (id) DO NOTHING`); err != nil {
			return nil, fmt.Errorf("ensure catalog_meta: %w", err)
		}
		desc := fmt.Sprintf("seedctl apply: points +%d ~%d -%d, edges +%d ~%d -%d",
			sum.PointsAdded, sum.PointsUpdated, sum.PointsDeleted,
			sum.EdgesAdded, sum.EdgesUpdated, sum.EdgesDeleted)
		if sum.CurriculaAdded+sum.CurriculaUpdated+sum.MappingsAdded+sum.MappingsUpdated+sum.MappingsDeleted > 0 {
			desc += fmt.Sprintf(", curricula +%d ~%d, mappings +%d ~%d -%d",
				sum.CurriculaAdded, sum.CurriculaUpdated,
				sum.MappingsAdded, sum.MappingsUpdated, sum.MappingsDeleted)
		}
		if sum.TracksAdded+sum.TracksUpdated > 0 {
			desc += fmt.Sprintf(", tracks +%d ~%d", sum.TracksAdded, sum.TracksUpdated)
		}
		if err := tx.QueryRow(ctx,
			`UPDATE catalog_meta SET version = version + 1, description = $1, updated_at = now()
			 WHERE id = 1 RETURNING version`, desc).Scan(&sum.Version); err != nil {
			return nil, fmt.Errorf("bump catalog version: %w", err)
		}
		sum.VersionBumped = true
		// 变更日志与版本 bump 同事务：一次 apply 的所有变更记在新版本号下，
		// knowledge-svc pull 据此做增量 diff（日志缺失时回退全量快照）
		for _, c := range changes {
			if _, err := tx.Exec(ctx,
				`INSERT INTO catalog_changes (version, entity_type, entity_id, op) VALUES ($1, $2, $3, $4)`,
				sum.Version, c.entityType, strconv.FormatInt(c.entityID, 10), c.op); err != nil {
				return nil, fmt.Errorf("log catalog change（需先应用迁移 000014_catalog_changes）: %w", err)
			}
		}
		sum.ChangesLogged = len(changes)
	} else {
		// 无变更：仅读当前版本用于汇总展示（行可能不存在，容忍）
		_ = tx.QueryRow(ctx, `SELECT version FROM catalog_meta WHERE id = 1`).Scan(&sum.Version)
	}

	if err := tx.Commit(ctx); err != nil {
		return nil, fmt.Errorf("commit: %w", err)
	}
	// 变更日志裁剪（best-effort）：保留最近 K 个版本；被裁剪区间的旧客户端
	// pull 时覆盖检测失败，自动回退全量快照，无需特殊处理
	pruned, err := PruneCatalogChanges(ctx, pool, CatalogLogKeepVersions())
	if err == nil {
		sum.LogPruned = pruned
	}
	return sum, nil
}

// PruneCatalogChanges 裁剪变更日志，保留最近 keepVersions 个版本（阈值 = max(version) - keepVersions）。
// 返回删除行数。日志表不存在（000014 未应用）等情况由调用方按 best-effort 忽略。
func PruneCatalogChanges(ctx context.Context, pool *pgxpool.Pool, keepVersions int64) (int64, error) {
	if keepVersions < 1 {
		keepVersions = 1
	}
	tag, err := pool.Exec(ctx,
		`DELETE FROM catalog_changes
		 WHERE version <= (SELECT COALESCE(MAX(version), 0) FROM catalog_changes) - $1`, keepVersions)
	if err != nil {
		return 0, fmt.Errorf("prune catalog_changes: %w", err)
	}
	return tag.RowsAffected(), nil
}

// CatalogLogKeepVersions 变更日志保留版本数：SEEDCTL_CATALOG_LOG_KEEP_VERSIONS，默认 50。
func CatalogLogKeepVersions() int64 {
	if v := os.Getenv("SEEDCTL_CATALOG_LOG_KEEP_VERSIONS"); v != "" {
		if n, err := strconv.ParseInt(v, 10, 64); err == nil && n > 0 {
			return n
		}
	}
	return 50
}

// resolveSubjects 学科名 → id。createMissing=true 时自动建缺失学科（幂等，
// 新建 id 经 created 返回，供 apply 记 catalog 变更日志）；false 时缺失即报错（防脏数据意外建科）。
func resolveSubjects(ctx context.Context, q queryer, ds *Dataset, createMissing bool) (map[string]int16, []int16, error) {
	names := map[string]bool{}
	for _, p := range ds.Points {
		if p.Subject == "" {
			return nil, nil, fmt.Errorf("point %s: 文件头缺 subject", p.Code)
		}
		names[p.Subject] = true
	}
	for _, t := range ds.Tracks {
		names[t.Subject] = true
	}
	for _, tag := range ds.Tags {
		names[tag.Subject] = true
	}
	ids := make(map[string]int16, len(names))
	var created []int16
	for name := range names {
		if createMissing {
			// id 无序列默认（subjects.id SMALLINT PK），取 max+1；CLI 单操作者场景可接受
			var newID int16
			err := q.QueryRow(ctx,
				`INSERT INTO subjects (id, name) SELECT COALESCE(MAX(id), 0) + 1, $1 FROM subjects
				 ON CONFLICT (name) DO NOTHING RETURNING id`, name).Scan(&newID)
			if err == nil {
				created = append(created, newID)
			} else if err != pgx.ErrNoRows { // ErrNoRows = 学科已存在，未新建
				return nil, nil, fmt.Errorf("create subject %q: %w", name, err)
			}
		}
		var id int16
		err := q.QueryRow(ctx, `SELECT id FROM subjects WHERE name = $1`, name).Scan(&id)
		if err == pgx.ErrNoRows {
			return nil, nil, fmt.Errorf("subjects 表缺少学科 %q（请先插入或用 --create-subject）", name)
		}
		if err != nil {
			return nil, nil, fmt.Errorf("resolve subject %q: %w", name, err)
		}
		ids[name] = id
	}
	return ids, created, nil
}

// loadDBState 读 diff 范围内的库中状态（数据集涉及 subject 下的知识点，及与其相连的边）。
func loadDBState(ctx context.Context, q queryer, subjectIDs map[string]int16) (*dbState, error) {
	ids := make([]int16, 0, len(subjectIDs))
	for _, id := range subjectIDs {
		ids = append(ids, id)
	}
	st := &dbState{byCode: map[string]dbPoint{}, edgeByKey: map[string]dbEdge{},
		curricula: map[string]dbCurriculum{}, mappings: map[string]dbMapping{},
		tracks: map[string]dbTrack{}, tags: map[string]dbTag{}}

	trackRows, err := q.Query(ctx, `
		SELECT id, subject_id, code, name, levels, metadata, sort_order, deprecated
		FROM competition_tracks ORDER BY id`)
	if err != nil {
		return nil, fmt.Errorf("load tracks（需先应用迁移 000049_competition_tracks）: %w", err)
	}
	defer trackRows.Close()
	for trackRows.Next() {
		var t dbTrack
		if err := trackRows.Scan(&t.ID, &t.SubjectID, &t.Code, &t.Name, &t.Levels, &t.Metadata, &t.SortOrder, &t.Deprecated); err != nil {
			return nil, fmt.Errorf("scan track: %w", err)
		}
		st.tracks[t.Code] = t
	}
	if err := trackRows.Err(); err != nil {
		return nil, fmt.Errorf("load tracks: %w", err)
	}

	tagRows, err := q.Query(ctx, `
		SELECT g.id, g.code, g.facet, g.subject_id, coalesce(t.code, ''), g.name, g.organizer,
		       g.stages, g.whitelist_years, g.visibility, g.origin, g.sort_order, g.deprecated
		FROM competition_tags g
		LEFT JOIN competition_tracks t ON t.id = g.track_id
		ORDER BY g.id`)
	if err != nil {
		return nil, fmt.Errorf("load tags（需先应用迁移 000049_competition_tracks）: %w", err)
	}
	defer tagRows.Close()
	for tagRows.Next() {
		var g dbTag
		if err := tagRows.Scan(&g.ID, &g.Code, &g.Facet, &g.SubjectID, &g.Track, &g.Name, &g.Organizer,
			&g.Stages, &g.WhitelistYears, &g.Visibility, &g.Origin, &g.SortOrder, &g.Deprecated); err != nil {
			return nil, fmt.Errorf("scan tag: %w", err)
		}
		st.tags[g.Code] = g
	}
	if err := tagRows.Err(); err != nil {
		return nil, fmt.Errorf("load tags: %w", err)
	}

	curRows, err := q.Query(ctx, `
		SELECT id, subject_id, code, name, publisher, stage, sort_order, deprecated, metadata
		FROM curricula WHERE subject_id = ANY($1) ORDER BY id`, ids)
	if err != nil {
		return nil, fmt.Errorf("load curricula（需先应用迁移 000023_curricula）: %w", err)
	}
	defer curRows.Close()
	for curRows.Next() {
		var c dbCurriculum
		if err := curRows.Scan(&c.ID, &c.SubjectID, &c.Code, &c.Name, &c.Publisher, &c.Stage, &c.SortOrder, &c.Deprecated, &c.Metadata); err != nil {
			return nil, fmt.Errorf("scan curriculum: %w", err)
		}
		st.curricula[curriculumKey(c.SubjectID, c.Code)] = c
	}
	if err := curRows.Err(); err != nil {
		return nil, fmt.Errorf("load curricula: %w", err)
	}

	rows, err := q.Query(ctx, `
		SELECT kp.id, kp.code, kp.subject_id, kp.parent_id, kp.name, kp.level,
		       lower(kp.grade_range), upper(kp.grade_range) - 1,
		       coalesce(kp.summary, ''), coalesce(kp.detail, 'null'::jsonb),
		       kp.sort_order, kp.deprecated, coalesce(c.code, ''),
		       coalesce(tr.code, ''), coalesce(kp.competition_level, '')
		FROM knowledge_points kp
		LEFT JOIN curricula c ON c.id = kp.curriculum_id
		LEFT JOIN competition_tracks tr ON tr.id = kp.track_id
		WHERE kp.code IS NOT NULL AND kp.subject_id = ANY($1)
		ORDER BY kp.id`, ids)
	if err != nil {
		return nil, fmt.Errorf("load points: %w", err)
	}
	defer rows.Close()
	for rows.Next() {
		var p dbPoint
		var detailRaw []byte
		if err := rows.Scan(&p.ID, &p.Code, &p.SubjectID, &p.ParentID, &p.Name, &p.Level,
			&p.GradeLo, &p.GradeHi, &p.Summary, &detailRaw, &p.SortOrder, &p.Deprecated, &p.Curriculum,
			&p.Track, &p.CompetitionLevel); err != nil {
			return nil, fmt.Errorf("scan point: %w", err)
		}
		if err := json.Unmarshal(detailRaw, &p.Detail); err != nil {
			return nil, fmt.Errorf("point %s: parse detail: %w", p.Code, err)
		}
		st.points = append(st.points, p)
		st.byCode[p.Code] = p
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("load points: %w", err)
	}

	edgeRows, err := q.Query(ctx, `
		SELECT e.id, f.code, t.code, e.type::text, e.weight, e.source, e.reviewed,
		       coalesce(e.reviewed_by, ''), (f.track_id IS NOT NULL OR t.track_id IS NOT NULL)
		FROM knowledge_edges e
		JOIN knowledge_points f ON f.id = e.from_kp
		JOIN knowledge_points t ON t.id = e.to_kp
		WHERE f.code IS NOT NULL AND t.code IS NOT NULL
		  AND (f.subject_id = ANY($1) OR t.subject_id = ANY($1))
		ORDER BY e.id`, ids)
	if err != nil {
		return nil, fmt.Errorf("load edges: %w", err)
	}
	defer edgeRows.Close()
	for edgeRows.Next() {
		var e dbEdge
		if err := edgeRows.Scan(&e.ID, &e.From, &e.To, &e.Type, &e.Weight, &e.Source,
			&e.Reviewed, &e.ReviewedBy, &e.Competition); err != nil {
			return nil, fmt.Errorf("scan edge: %w", err)
		}
		st.edges = append(st.edges, e)
		st.edgeByKey[edgeKey(e.From, e.To, e.Type)] = e
	}
	if err := edgeRows.Err(); err != nil {
		return nil, fmt.Errorf("load edges: %w", err)
	}

	mapRows, err := q.Query(ctx, `
		SELECT m.id, f.code, t.code, m.relation, m.weight
		FROM kp_mappings m
		JOIN knowledge_points f ON f.id = m.from_kp
		JOIN knowledge_points t ON t.id = m.to_kp
		WHERE f.code IS NOT NULL AND t.code IS NOT NULL
		  AND (f.subject_id = ANY($1) OR t.subject_id = ANY($1))
		ORDER BY m.id`, ids)
	if err != nil {
		return nil, fmt.Errorf("load mappings（需先应用迁移 000023_curricula）: %w", err)
	}
	defer mapRows.Close()
	for mapRows.Next() {
		var m dbMapping
		if err := mapRows.Scan(&m.ID, &m.From, &m.To, &m.Relation, &m.Weight); err != nil {
			return nil, fmt.Errorf("scan mapping: %w", err)
		}
		st.mappings[mappingKey(m.From, m.To)] = m
	}
	if err := mapRows.Err(); err != nil {
		return nil, fmt.Errorf("load mappings: %w", err)
	}
	return st, nil
}

// diffState 纯函数：对比种子数据集与库中快照（输出按 key 排序，保证报告稳定）。
func diffState(ds *Dataset, st *dbState, subjectIDs map[string]int16) *DiffResult {
	r := &DiffResult{}
	idToCode := make(map[int64]string, len(st.points))
	for _, dp := range st.points {
		idToCode[dp.ID] = dp.Code
	}

	for _, c := range ds.Curricula {
		key := c.Subject + "/" + c.Code
		dc, ok := st.curricula[curriculumKey(subjectIDs[c.Subject], c.Code)]
		switch {
		case !ok:
			r.AddedCurricula = append(r.AddedCurricula, Change{Key: key, Label: c.Name})
		case c.Synthesized: // 无 meta 合成的默认元信息不覆盖库中已有值
			r.CleanCurricula++
		default:
			if ch := compareCurriculum(c, dc); len(ch) > 0 {
				r.ChangedCurricula = append(r.ChangedCurricula, Change{Key: key, Label: c.Name, Details: ch})
			} else {
				r.CleanCurricula++
			}
		}
	}
	seedMappingKeys := make(map[string]bool, len(ds.Mappings))
	for _, m := range ds.Mappings {
		key := mappingKey(m.From, m.To)
		seedMappingKeys[key] = true
		label := m.From + "→" + m.To
		dm, ok := st.mappings[key]
		if !ok {
			r.AddedMappings = append(r.AddedMappings, Change{Key: key, Label: label})
			continue
		}
		if ch := compareMapping(m, dm); len(ch) > 0 {
			r.ChangedMappings = append(r.ChangedMappings, Change{Key: key, Label: label, Details: ch})
		} else {
			r.CleanMappings++
		}
	}
	for key, dm := range st.mappings {
		if !seedMappingKeys[key] {
			r.OrphanMappings = append(r.OrphanMappings, Change{Key: key, Label: dm.From + "→" + dm.To})
		}
	}

	for _, t := range ds.Tracks {
		dt, ok := st.tracks[t.Code]
		if !ok {
			r.AddedTracks = append(r.AddedTracks, Change{Key: t.Code, Label: t.Name})
		} else if ch := compareTrack(t, subjectIDs[t.Subject], dt); len(ch) > 0 {
			r.ChangedTracks = append(r.ChangedTracks, Change{Key: t.Code, Label: t.Name, Details: ch})
		} else {
			r.CleanTracks++
		}
	}
	inScope := make(map[int16]bool, len(subjectIDs))
	for _, id := range subjectIDs {
		inScope[id] = true
	}
	seedTagCodes := make(map[string]bool, len(ds.Tags))
	for _, tag := range ds.Tags {
		seedTagCodes[tag.Code] = true
		dt, ok := st.tags[tag.Code]
		if !ok {
			r.AddedTags = append(r.AddedTags, Change{Key: tag.Code, Label: tag.Name})
		} else if ch := compareTag(tag, subjectIDs[tag.Subject], dt); len(ch) > 0 {
			r.ChangedTags = append(r.ChangedTags, Change{Key: tag.Code, Label: tag.Name, Details: ch})
		} else {
			r.CleanTags++
		}
	}
	for code, dt := range st.tags {
		if dt.Origin == "seed" && !dt.Deprecated && inScope[dt.SubjectID] && !seedTagCodes[code] {
			r.OrphanTags = append(r.OrphanTags, Change{Key: code, Label: dt.Name})
		}
	}

	seedCodes := make(map[string]bool, len(ds.Points))
	for _, p := range ds.Points {
		seedCodes[p.Code] = true
		dp, ok := st.byCode[p.Code]
		if !ok {
			r.AddedPoints = append(r.AddedPoints, Change{Key: p.Code, Label: p.Name})
			continue
		}
		parentCode := ""
		if dp.ParentID != nil {
			parentCode = idToCode[*dp.ParentID]
		}
		if ch := comparePoint(p, subjectIDs[p.Subject], parentCode, dp); len(ch) > 0 {
			r.ChangedPoints = append(r.ChangedPoints, Change{Key: p.Code, Label: p.Name, Details: ch})
		} else {
			r.CleanPoints++
		}
	}
	for _, dp := range st.points {
		if !seedCodes[dp.Code] {
			r.OrphanPoints = append(r.OrphanPoints, Change{Key: dp.Code, Label: dp.Name})
		}
	}

	seedEdgeKeys := make(map[string]bool, len(ds.Edges))
	for _, e := range ds.Edges {
		key := edgeKey(e.From, e.To, e.Type)
		seedEdgeKeys[key] = true
		de, ok := st.edgeByKey[key]
		if !ok {
			r.AddedEdges = append(r.AddedEdges, Change{Key: key, Label: e.Note})
			continue
		}
		if ch := compareEdge(e, de); len(ch) > 0 {
			r.ChangedEdges = append(r.ChangedEdges, Change{Key: key, Label: e.Note, Details: ch})
		} else {
			r.CleanEdges++
		}
	}
	for _, de := range st.edges {
		key := edgeKey(de.From, de.To, de.Type)
		if !seedEdgeKeys[key] {
			r.OrphanEdges = append(r.OrphanEdges, Change{Key: key})
		}
	}

	sortChanges := func(cs []Change) { sort.Slice(cs, func(i, j int) bool { return cs[i].Key < cs[j].Key }) }
	sortChanges(r.AddedPoints)
	sortChanges(r.ChangedPoints)
	sortChanges(r.OrphanPoints)
	sortChanges(r.AddedEdges)
	sortChanges(r.ChangedEdges)
	sortChanges(r.OrphanEdges)
	sortChanges(r.AddedCurricula)
	sortChanges(r.ChangedCurricula)
	sortChanges(r.AddedMappings)
	sortChanges(r.ChangedMappings)
	sortChanges(r.OrphanMappings)
	sortChanges(r.AddedTracks)
	sortChanges(r.ChangedTracks)
	sortChanges(r.AddedTags)
	sortChanges(r.ChangedTags)
	sortChanges(r.OrphanTags)
	return r
}

// compareTrack 返回种子轨道与库轨道的字段级差异（空切片 = 一致）。
func compareTrack(t Track, subjectID int16, dt dbTrack) []string {
	var ch []string
	if dt.SubjectID != subjectID {
		ch = append(ch, fmt.Sprintf("subject_id: %d → %d", dt.SubjectID, subjectID))
	}
	if dt.Name != t.Name {
		ch = append(ch, fmt.Sprintf("name: %q → %q", dt.Name, t.Name))
	}
	if dt.SortOrder != int32(t.SortOrder) {
		ch = append(ch, fmt.Sprintf("sort_order: %d → %d", dt.SortOrder, t.SortOrder))
	}
	if dt.Deprecated != t.Deprecated {
		ch = append(ch, fmt.Sprintf("deprecated: %v → %v", dt.Deprecated, t.Deprecated))
	}
	var levels []competition.Level
	if err := json.Unmarshal(dt.Levels, &levels); err != nil || !reflect.DeepEqual(levels, t.Levels) {
		ch = append(ch, "levels 有差异")
	}
	if t.metadata() != competition.DecodeTrackMetadata(dt.Metadata) {
		ch = append(ch, "track review metadata changed")
	}
	return ch
}

// compareTag 返回种子标签与库标签的字段级差异（空切片 = 一致）。
func compareTag(tag CompetitionTag, subjectID int16, dt dbTag) []string {
	var ch []string
	if dt.Origin != "seed" {
		ch = append(ch, fmt.Sprintf("origin: %q（内容审核提议标签，种子不能覆盖）", dt.Origin))
	}
	if dt.Facet != tag.Facet {
		ch = append(ch, fmt.Sprintf("facet: %q → %q", dt.Facet, tag.Facet))
	}
	if dt.SubjectID != subjectID {
		ch = append(ch, fmt.Sprintf("subject_id: %d → %d", dt.SubjectID, subjectID))
	}
	if dt.Track != tag.Track {
		ch = append(ch, fmt.Sprintf("track: %q → %q", dt.Track, tag.Track))
	}
	if dt.Name != tag.Name {
		ch = append(ch, fmt.Sprintf("name: %q → %q", dt.Name, tag.Name))
	}
	if dt.Organizer != tag.Organizer {
		ch = append(ch, fmt.Sprintf("organizer: %q → %q", dt.Organizer, tag.Organizer))
	}
	if !equalStrings(dt.Stages, tag.Stages) {
		ch = append(ch, fmt.Sprintf("stages: %v → %v", dt.Stages, tag.Stages))
	}
	sameYears := len(dt.WhitelistYears) == len(tag.WhitelistYears)
	for i := 0; sameYears && i < len(dt.WhitelistYears); i++ {
		sameYears = int(dt.WhitelistYears[i]) == tag.WhitelistYears[i]
	}
	if !sameYears {
		ch = append(ch, fmt.Sprintf("whitelist_years: %v → %v", dt.WhitelistYears, tag.WhitelistYears))
	}
	if dt.Visibility != tag.visibility() {
		ch = append(ch, fmt.Sprintf("visibility: %q → %q", dt.Visibility, tag.visibility()))
	}
	if dt.SortOrder != int32(tag.SortOrder) {
		ch = append(ch, fmt.Sprintf("sort_order: %d → %d", dt.SortOrder, tag.SortOrder))
	}
	if dt.Deprecated != tag.Deprecated {
		ch = append(ch, fmt.Sprintf("deprecated: %v → %v", dt.Deprecated, tag.Deprecated))
	}
	return ch
}

// comparePoint 返回种子点与库点的字段级差异（空切片 = 一致）。
func comparePoint(p Point, subjectID int16, dbParentCode string, dp dbPoint) []string {
	var ch []string
	if dp.SubjectID != subjectID {
		ch = append(ch, fmt.Sprintf("subject_id: %d → %d", dp.SubjectID, subjectID))
	}
	if dp.Name != p.Name {
		ch = append(ch, fmt.Sprintf("name: %q → %q", dp.Name, p.Name))
	}
	if dp.Level != int16(p.Level) {
		ch = append(ch, fmt.Sprintf("level: %d → %d", dp.Level, p.Level))
	}
	if dbParentCode != p.Parent {
		ch = append(ch, fmt.Sprintf("parent: %q → %q", dbParentCode, p.Parent))
	}
	var lo, hi *int32
	if len(p.GradeRange) == 2 {
		l, h := int32(p.GradeRange[0]), int32(p.GradeRange[1])
		lo, hi = &l, &h
	}
	if !eqInt32(dp.GradeLo, lo) || !eqInt32(dp.GradeHi, hi) {
		ch = append(ch, fmt.Sprintf("grade_range: %s → %s", fmtRange(dp.GradeLo, dp.GradeHi), fmtRange(lo, hi)))
	}
	if dp.Summary != p.Summary {
		ch = append(ch, "summary 有差异")
	}
	if !equalStrings(dp.Detail.Formulas, p.Detail.Formulas) || !equalStrings(dp.Detail.Examples, p.Detail.Examples) {
		ch = append(ch, "detail 有差异")
	}
	if dp.SortOrder != int32(p.SortOrder) {
		ch = append(ch, fmt.Sprintf("sort_order: %d → %d", dp.SortOrder, p.SortOrder))
	}
	if dp.Deprecated != p.Deprecated {
		ch = append(ch, fmt.Sprintf("deprecated: %v → %v", dp.Deprecated, p.Deprecated))
	}
	if p.Curriculum != "" && dp.Curriculum != p.Curriculum {
		ch = append(ch, fmt.Sprintf("curriculum: %q → %q", dp.Curriculum, p.Curriculum))
	}
	if dp.Track != p.Track {
		ch = append(ch, fmt.Sprintf("track: %q → %q", dp.Track, p.Track))
	}
	if dp.CompetitionLevel != p.CompetitionLevel {
		ch = append(ch, fmt.Sprintf("competition_level: %q → %q", dp.CompetitionLevel, p.CompetitionLevel))
	}
	return ch
}

// compareCurriculum 返回种子版本元信息与库的字段级差异（空切片 = 一致）。
func compareCurriculum(c Curriculum, dc dbCurriculum) []string {
	var ch []string
	if dc.Name != c.Name {
		ch = append(ch, fmt.Sprintf("name: %q → %q", dc.Name, c.Name))
	}
	if dc.Publisher != c.Publisher {
		ch = append(ch, fmt.Sprintf("publisher: %q → %q", dc.Publisher, c.Publisher))
	}
	if dc.Stage != c.Stage {
		ch = append(ch, fmt.Sprintf("stage: %q → %q", dc.Stage, c.Stage))
	}
	if dc.SortOrder != int32(c.SortOrder) {
		ch = append(ch, fmt.Sprintf("sort_order: %d → %d", dc.SortOrder, c.SortOrder))
	}
	if dc.Deprecated != c.Deprecated {
		ch = append(ch, fmt.Sprintf("deprecated: %v → %v", dc.Deprecated, c.Deprecated))
	}
	if c.metadata() != course.Decode(dc.Metadata, dc.Stage) {
		ch = append(ch, "curriculum publication metadata changed")
	}
	return ch
}

// compareMapping 返回种子映射与库映射的差异；weight 列是 REAL，先转 float32 比较。
func compareMapping(m Mapping, dm dbMapping) []string {
	var ch []string
	if m.Relation != dm.Relation {
		ch = append(ch, fmt.Sprintf("relation: %q → %q", dm.Relation, m.Relation))
	}
	if w := mappingWeight(m.Weight); w != dm.Weight {
		ch = append(ch, fmt.Sprintf("weight: %g → %g", dm.Weight, w))
	}
	return ch
}

// compareEdge 返回种子边与库边的字段级差异（空切片 = 一致）。
// weight 列是 REAL（float4），种子值先转 float32 再比较，避免精度误差误报。
func compareEdge(e Edge, de dbEdge) []string {
	var ch []string
	if float32(e.Weight) != de.Weight {
		ch = append(ch, fmt.Sprintf("weight: %g → %g", de.Weight, e.Weight))
	}
	if e.Source != de.Source {
		ch = append(ch, fmt.Sprintf("source: %q → %q", de.Source, e.Source))
	}
	if reviewed := edgeReviewed(e); reviewed != de.Reviewed {
		ch = append(ch, fmt.Sprintf("reviewed: %v → %v", de.Reviewed, reviewed))
	}
	if e.ReviewedBy != de.ReviewedBy {
		ch = append(ch, fmt.Sprintf("reviewed_by: %q → %q", de.ReviewedBy, e.ReviewedBy))
	}
	return ch
}

func eqInt32(a, b *int32) bool {
	if a == nil || b == nil {
		return a == b
	}
	return *a == *b
}

// equalStrings 比较字符串切片（nil 与空切片视为相等）。
func equalStrings(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func fmtRange(lo, hi *int32) string {
	if lo == nil || hi == nil {
		return "NULL"
	}
	return fmt.Sprintf("[%d,%d]", *lo, *hi)
}
