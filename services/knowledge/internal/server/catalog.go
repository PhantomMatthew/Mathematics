// catalog 域同步（SYNC_PROTOCOL.md §5.3，全局版本号制）。
// 下发策略：
//   - req.Version >= 当前版本：空变更（ETag/304 语义不变）
//   - req.Version == 0（新设备）：全量快照
//   - 0 < req.Version < 当前版本 且 catalog_changes 日志完整覆盖 (req.Version, 当前]：
//     增量 diff（full_snapshot=false，payload={"changes":[...]}，语义同 user_data 域 changes）
//   - 日志被裁剪 / 断层 / 表不存在（000014 未应用）：回退全量快照（正确性兜底）
package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strconv"

	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/repo/sqlcdb"
)

// catalogChangeDTO 增量 diff 下发的单条变更（网关原样透传为 REST changes[]）。
// op=upsert 带实体全量 JSON（与全量快照同一 marshal 路径产出的形状），op=delete 无 payload。
type catalogChangeDTO struct {
	EntityType string          `json:"entity_type"`
	EntityID   string          `json:"entity_id"`
	Op         string          `json:"op"`
	Payload    json.RawMessage `json:"payload,omitempty"`
}

func (s *KnowledgeServer) CatalogPull(ctx context.Context, req *knowledgev1.CatalogPullRequest) (*knowledgev1.CatalogPullResponse, error) {
	if _, err := userID(ctx); err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	version, err := q.GetCatalogVersion(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "catalog version: %v", err)
	}
	resp := &knowledgev1.CatalogPullResponse{
		Version: version,
		Etag:    fmt.Sprintf(`"catalog-v%d"`, version),
	}
	if req.Version >= version {
		return resp, nil // 无更新
	}

	if req.Version > 0 {
		diff, ok, err := s.catalogDiff(ctx, q, req.Version, version)
		if err != nil {
			return nil, status.Errorf(codes.Internal, "catalog diff: %v", err)
		}
		if ok {
			resp.Payload = diff
			return resp, nil
		}
	}

	// 全量快照：version=0（新设备），或变更日志覆盖不完整时的回退
	subjects, err := q.ListSubjects(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "snapshot subjects: %v", err)
	}
	points, err := q.CatalogSnapshotPoints(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "snapshot points: %v", err)
	}
	edges, err := q.CatalogSnapshotEdges(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "snapshot edges: %v", err)
	}
	curricula, err := q.CatalogSnapshotCurricula(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "snapshot curricula: %v", err)
	}
	mappings, err := q.CatalogSnapshotMappings(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "snapshot mappings: %v", err)
	}
	tracks, err := q.CatalogSnapshotTracks(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "snapshot competition tracks: %v", err)
	}
	compNodes, err := q.CatalogSnapshotCompetitionNodes(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "snapshot competition nodes: %v", err)
	}
	compEdges, err := q.CatalogSnapshotCompetitionEdges(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "snapshot competition edges: %v", err)
	}
	trackPayload := make([]catalogTrack, 0, len(tracks))
	for _, t := range tracks {
		trackPayload = append(trackPayload, toCatalogTrack(t))
	}
	nodePayload := make([]catalogCompetitionNode, 0, len(compNodes))
	for _, p := range compNodes {
		nodePayload = append(nodePayload, toCatalogCompetitionNode(p))
	}
	edgePayload := make([]catalogCompetitionEdge, 0, len(compEdges))
	for _, e := range compEdges {
		edgePayload = append(edgePayload, toCatalogCompetitionEdge(e))
	}
	payload, err := json.Marshal(map[string]any{
		"subjects": subjects, "knowledge_points": points, "knowledge_edges": edges,
		"curricula": curricula, "kp_mappings": mappings,
		"competition_tracks": trackPayload, "competition_nodes": nodePayload, "competition_edges": edgePayload,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "marshal snapshot: %v", err)
	}
	resp.FullSnapshot = true
	resp.Payload = payload
	return resp, nil
}

// catalogDiff 用 catalog_changes 日志组装 (from, to] 区间的增量 diff。
// ok=false 表示日志覆盖不完整（裁剪/断层/表不存在），调用方回退全量快照。
func (s *KnowledgeServer) catalogDiff(ctx context.Context, q *sqlcdb.Queries, from, to int64) ([]byte, bool, error) {
	covered, err := q.CatalogChangesCoverage(ctx, from)
	if err != nil {
		// 42P01 = undefined_table：000014 未应用的库直接回退全量，不阻塞旧部署
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) && pgErr.Code == "42P01" {
			return nil, false, nil
		}
		return nil, false, err
	}
	// 每次版本推进都有实际写入且写入必记日志，故完整覆盖 ⇔ 区间内版本数齐全
	if covered != to-from {
		return nil, false, nil
	}
	rows, err := q.CatalogChangesSince(ctx, from)
	if err != nil {
		return nil, false, err
	}
	changes, err := s.materializeCatalogChanges(ctx, q, rows)
	if err != nil {
		return nil, false, err
	}
	payload, err := json.Marshal(map[string]any{"changes": changes})
	if err != nil {
		return nil, false, fmt.Errorf("marshal diff: %w", err)
	}
	return payload, true, nil
}

// materializeCatalogChanges 读出 upsert 实体的当前库状态，交给纯函数组装。
func (s *KnowledgeServer) materializeCatalogChanges(ctx context.Context, q *sqlcdb.Queries, rows []sqlcdb.CatalogChange) ([]catalogChangeDTO, error) {
	var subjectIDs []int16
	var pointIDs, edgeIDs, mappingIDs []int64
	var curriculumIDs []int16
	needTracks := false
	for _, r := range rows {
		if r.Op != "upsert" {
			continue
		}
		id, err := strconv.ParseInt(r.EntityID, 10, 64)
		if err != nil {
			continue // 非法 id 的日志行跳过（delete 行无需物化）
		}
		switch r.EntityType {
		case "subject":
			subjectIDs = append(subjectIDs, int16(id))
		case "knowledge_point", "competition_node":
			pointIDs = append(pointIDs, id)
		case "knowledge_edge", "competition_edge":
			edgeIDs = append(edgeIDs, id)
		case "curriculum":
			curriculumIDs = append(curriculumIDs, int16(id))
		case "kp_mapping":
			mappingIDs = append(mappingIDs, id)
		case "competition_track":
			needTracks = true
		}
	}

	subjects := map[int64]sqlcdb.Subject{}
	if len(subjectIDs) > 0 {
		list, err := q.CatalogSubjectsByIDs(ctx, subjectIDs)
		if err != nil {
			return nil, fmt.Errorf("load subjects: %w", err)
		}
		for _, v := range list {
			subjects[int64(v.ID)] = v
		}
	}
	points := map[int64]sqlcdb.KnowledgePoint{}
	if len(pointIDs) > 0 {
		list, err := q.CatalogPointsByIDs(ctx, pointIDs)
		if err != nil {
			return nil, fmt.Errorf("load points: %w", err)
		}
		for _, v := range list {
			points[v.ID] = v
		}
	}
	edges := map[int64]sqlcdb.KnowledgeEdge{}
	if len(edgeIDs) > 0 {
		list, err := q.CatalogEdgesByIDs(ctx, edgeIDs)
		if err != nil {
			return nil, fmt.Errorf("load edges: %w", err)
		}
		for _, v := range list {
			edges[v.ID] = v
		}
	}
	ext := catalogExtra{
		curricula: map[int64]sqlcdb.Curricula{}, mappings: map[int64]sqlcdb.KpMapping{},
		tracks: map[int64]sqlcdb.CompetitionTrack{},
	}
	if needTracks {
		list, err := q.CatalogSnapshotTracks(ctx)
		if err != nil {
			return nil, fmt.Errorf("load competition tracks: %w", err)
		}
		for _, v := range list {
			ext.tracks[int64(v.ID)] = v
		}
	}
	if len(curriculumIDs) > 0 {
		list, err := q.CatalogCurriculaByIDs(ctx, curriculumIDs)
		if err != nil {
			return nil, fmt.Errorf("load curricula: %w", err)
		}
		for _, v := range list {
			ext.curricula[int64(v.ID)] = v
		}
	}
	if len(mappingIDs) > 0 {
		list, err := q.CatalogMappingsByIDs(ctx, mappingIDs)
		if err != nil {
			return nil, fmt.Errorf("load kp mappings: %w", err)
		}
		for _, v := range list {
			ext.mappings[v.ID] = v
		}
	}
	return assembleCatalogChanges(rows, subjects, points, edges, ext)
}

// catalogExtra 多教材版本（000023）与竞赛轨道（000049）新增的 catalog 实体。
type catalogExtra struct {
	curricula map[int64]sqlcdb.Curricula
	mappings  map[int64]sqlcdb.KpMapping
	tracks    map[int64]sqlcdb.CompetitionTrack
}

// catalogTrack 竞赛轨道下发形状：levels / metadata 以 JSON 下发（[]byte 直接 marshal 会变成 base64）。
type catalogTrack struct {
	ID         int16           `json:"id"`
	SubjectID  int16           `json:"subject_id"`
	Code       string          `json:"code"`
	Name       string          `json:"name"`
	Levels     json.RawMessage `json:"levels"`
	Metadata   json.RawMessage `json:"metadata"`
	SortOrder  int16           `json:"sort_order"`
	Deprecated bool            `json:"deprecated"`
}

// catalogCompetitionNode 竞赛轨道节点：不含 grade_range / curriculum_id，detail 以 JSON 对象下发。
type catalogCompetitionNode struct {
	ID               int64           `json:"id"`
	SubjectID        int16           `json:"subject_id"`
	TrackID          int16           `json:"track_id"`
	ParentID         pgtype.Int8     `json:"parent_id"`
	Code             pgtype.Text     `json:"code"`
	Name             string          `json:"name"`
	Level            int16           `json:"level"`
	CompetitionLevel pgtype.Text     `json:"competition_level"`
	Summary          pgtype.Text     `json:"summary"`
	Detail           json.RawMessage `json:"detail"`
	SortOrder        int32           `json:"sort_order"`
}

type catalogCompetitionEdge struct {
	ID     int64             `json:"id"`
	FromKp int64             `json:"from_kp"`
	ToKp   int64             `json:"to_kp"`
	Type   sqlcdb.KpEdgeType `json:"type"`
	Weight float32           `json:"weight"`
}

func toCatalogTrack(t sqlcdb.CompetitionTrack) catalogTrack {
	return catalogTrack{
		ID: t.ID, SubjectID: t.SubjectID, Code: t.Code, Name: t.Name,
		Levels: jsonOr(t.Levels, '[', "[]"), Metadata: jsonOr(t.Metadata, '{', "{}"),
		SortOrder: t.SortOrder, Deprecated: t.Deprecated,
	}
}

func toCatalogCompetitionNode(p sqlcdb.KnowledgePoint) catalogCompetitionNode {
	return catalogCompetitionNode{
		ID: p.ID, SubjectID: p.SubjectID, TrackID: p.TrackID.Int16, ParentID: p.ParentID,
		Code: p.Code, Name: p.Name, Level: p.Level, CompetitionLevel: p.CompetitionLevel,
		Summary: p.Summary, Detail: jsonOr(p.Detail, '{', "{}"), SortOrder: p.SortOrder,
	}
}

func toCatalogCompetitionEdge(e sqlcdb.KnowledgeEdge) catalogCompetitionEdge {
	return catalogCompetitionEdge{ID: e.ID, FromKp: e.FromKp, ToKp: e.ToKp, Type: e.Type, Weight: e.Weight}
}

// jsonOr 返回以 open 开头的合法 JSON 原文，否则回退 fallback（JSONB 为空或类型不符时）。
func jsonOr(raw []byte, open byte, fallback string) json.RawMessage {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 || trimmed[0] != open || !json.Valid(trimmed) {
		return json.RawMessage(fallback)
	}
	return json.RawMessage(trimmed)
}

// assembleCatalogChanges 纯函数：把去重后的日志行物化为下发变更。
// upsert 按当前库状态出 payload（自动获得跨版本最终态）；实体已不存在、
// 知识点已 deprecated、边未 reviewed 时转为 delete——与全量快照的可见性口径一致。
// knowledge_point 与 competition_node 同表，按 track_id 是否为空区分可见类型。
// 输出顺序：subject → curriculum → knowledge_point → knowledge_edge → kp_mapping
// → competition_track → competition_node → competition_edge，类型内按实体 id 升序
// （父实体先于引用它的实体下发）。
func assembleCatalogChanges(
	rows []sqlcdb.CatalogChange,
	subjects map[int64]sqlcdb.Subject,
	points map[int64]sqlcdb.KnowledgePoint,
	edges map[int64]sqlcdb.KnowledgeEdge,
	ext catalogExtra,
) ([]catalogChangeDTO, error) {
	byType := map[string]map[int64]catalogChangeDTO{
		"subject": {}, "curriculum": {}, "knowledge_point": {}, "knowledge_edge": {}, "kp_mapping": {},
		"competition_track": {}, "competition_node": {}, "competition_edge": {},
	}
	for _, r := range rows {
		bucket, ok := byType[r.EntityType]
		if !ok {
			continue // 未知实体类型的日志行跳过，不阻断整包下发
		}
		id, err := strconv.ParseInt(r.EntityID, 10, 64)
		if err != nil {
			continue
		}
		dto := catalogChangeDTO{EntityType: r.EntityType, EntityID: r.EntityID, Op: "delete"}
		if r.Op == "upsert" {
			var entity any
			visible := true
			switch r.EntityType {
			case "subject":
				if v, ok := subjects[id]; ok {
					entity = v
				} else {
					visible = false
				}
			case "knowledge_point":
				if v, ok := points[id]; ok && !v.Deprecated && !v.TrackID.Valid {
					entity = v
				} else {
					visible = false
				}
			case "knowledge_edge":
				if v, ok := edges[id]; ok && v.Reviewed {
					entity = v
				} else {
					visible = false
				}
			case "curriculum":
				if v, ok := ext.curricula[id]; ok {
					entity = v
				} else {
					visible = false
				}
			case "kp_mapping":
				if v, ok := ext.mappings[id]; ok {
					entity = v
				} else {
					visible = false
				}
			case "competition_track":
				if v, ok := ext.tracks[id]; ok {
					entity = toCatalogTrack(v)
				} else {
					visible = false
				}
			case "competition_node":
				if v, ok := points[id]; ok && !v.Deprecated && v.TrackID.Valid {
					entity = toCatalogCompetitionNode(v)
				} else {
					visible = false
				}
			case "competition_edge":
				if v, ok := edges[id]; ok && v.Reviewed {
					entity = toCatalogCompetitionEdge(v)
				} else {
					visible = false
				}
			}
			if visible {
				raw, err := json.Marshal(entity)
				if err != nil {
					return nil, fmt.Errorf("marshal %s %s: %w", r.EntityType, r.EntityID, err)
				}
				dto.Op = "upsert"
				dto.Payload = raw
			}
		}
		bucket[id] = dto
	}

	order := []string{
		"subject", "curriculum", "knowledge_point", "knowledge_edge", "kp_mapping",
		"competition_track", "competition_node", "competition_edge",
	}
	out := make([]catalogChangeDTO, 0, len(rows))
	for _, t := range order {
		ids := make([]int64, 0, len(byType[t]))
		for id := range byType[t] {
			ids = append(ids, id)
		}
		sort.Slice(ids, func(i, j int) bool { return ids[i] < ids[j] })
		for _, id := range ids {
			out = append(out, byType[t][id])
		}
	}
	return out, nil
}
