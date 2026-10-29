package server

// assembleCatalogChanges 纯函数单测（无 DB）：最终态物化与 delete 转换规则。

import (
	"encoding/json"
	"testing"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/phantommatthew/mathematics/services/knowledge/internal/repo/sqlcdb"
)

func changeRow(id int64, entityType, entityID, op string) sqlcdb.CatalogChange {
	return sqlcdb.CatalogChange{ID: id, Version: 7, EntityType: entityType, EntityID: entityID, Op: op}
}

func TestAssembleCatalogChanges(t *testing.T) {
	point := sqlcdb.KnowledgePoint{ID: 101, SubjectID: 1, Name: "一元二次方程"}
	deprecated := sqlcdb.KnowledgePoint{ID: 102, SubjectID: 1, Name: "已下线", Deprecated: true}
	edgeOK := sqlcdb.KnowledgeEdge{ID: 5, FromKp: 1, ToKp: 101, Type: sqlcdb.KpEdgeTypePREREQUISITE, Reviewed: true}
	edgeUnreviewed := sqlcdb.KnowledgeEdge{ID: 6, FromKp: 1, ToKp: 102, Reviewed: false}

	rows := []sqlcdb.CatalogChange{
		changeRow(1, "knowledge_point", "101", "upsert"),  // 正常 upsert
		changeRow(2, "knowledge_point", "102", "upsert"),  // deprecated → delete
		changeRow(3, "knowledge_point", "103", "upsert"),  // 库中已不存在 → delete
		changeRow(4, "knowledge_point", "104", "delete"),  // 显式 delete 直通
		changeRow(5, "knowledge_edge", "5", "upsert"),     // 已审核边 upsert
		changeRow(6, "knowledge_edge", "6", "upsert"),     // 未审核边 → delete
		changeRow(7, "subject", "2", "upsert"),            // 学科 upsert
		changeRow(8, "subject", "3", "upsert"),            // 学科已不存在 → delete
		changeRow(9, "unknown_type", "1", "upsert"),       // 未知类型跳过
		changeRow(10, "knowledge_point", "abc", "upsert"), // 非法 id 跳过
		changeRow(11, "curriculum", "3", "upsert"),        // 教材版本 upsert
		changeRow(12, "curriculum", "4", "upsert"),        // 版本已不存在 → delete
		changeRow(13, "kp_mapping", "9", "upsert"),        // 跨版本映射 upsert
		changeRow(14, "kp_mapping", "10", "delete"),       // 映射 delete 直通
	}
	changes, err := assembleCatalogChanges(rows,
		map[int64]sqlcdb.Subject{2: {ID: 2, Name: "数学"}},
		map[int64]sqlcdb.KnowledgePoint{101: point, 102: deprecated},
		map[int64]sqlcdb.KnowledgeEdge{5: edgeOK, 6: edgeUnreviewed},
		catalogExtra{
			curricula: map[int64]sqlcdb.Curricula{3: {ID: 3, SubjectID: 2, Code: "junior-bsd", Name: "北师大版初中"}},
			mappings:  map[int64]sqlcdb.KpMapping{9: {ID: 9, FromKp: 101, ToKp: 105, Relation: "EQUIVALENT", Weight: 1}},
		},
	)
	if err != nil {
		t.Fatalf("assemble: %v", err)
	}

	type want struct {
		entityType, entityID, op string
	}
	wants := []want{
		{"subject", "2", "upsert"}, // subject 组在前，组内按 id 升序
		{"subject", "3", "delete"},
		{"curriculum", "3", "upsert"}, // curriculum 在 subject 之后、knowledge_point 之前
		{"curriculum", "4", "delete"},
		{"knowledge_point", "101", "upsert"},
		{"knowledge_point", "102", "delete"},
		{"knowledge_point", "103", "delete"},
		{"knowledge_point", "104", "delete"},
		{"knowledge_edge", "5", "upsert"},
		{"knowledge_edge", "6", "delete"},
		{"kp_mapping", "9", "upsert"},
		{"kp_mapping", "10", "delete"},
	}
	if len(changes) != len(wants) {
		t.Fatalf("changes 数量 = %d, want %d: %+v", len(changes), len(wants), changes)
	}
	for i, w := range wants {
		c := changes[i]
		if c.EntityType != w.entityType || c.EntityID != w.entityID || c.Op != w.op {
			t.Errorf("changes[%d] = %+v, want %+v", i, c, w)
		}
		if w.op == "upsert" && len(c.Payload) == 0 {
			t.Errorf("changes[%d] upsert 应带 payload", i)
		}
		if w.op == "delete" && len(c.Payload) != 0 {
			t.Errorf("changes[%d] delete 不应带 payload", i)
		}
	}

	// upsert payload 与全量快照同一 marshal 路径（sqlcdb 模型直出）
	var p map[string]any
	if err := json.Unmarshal(changes[4].Payload, &p); err != nil {
		t.Fatalf("payload 应为 JSON 对象: %v", err)
	}
	if p["id"].(float64) != 101 || p["name"] != "一元二次方程" {
		t.Errorf("payload 内容不符: %s", changes[4].Payload)
	}
}

func TestAssembleCatalogChangesGradeRangeShape(t *testing.T) {
	// grade_range 是 int4range：确认 diff payload 的形状与快照一致（pgtype.Range 默认编码）
	pt := sqlcdb.KnowledgePoint{
		ID: 1, SubjectID: 1, Name: "x",
		GradeRange: pgtype.Range[pgtype.Int4]{
			Lower: pgtype.Int4{Int32: 9, Valid: true}, Upper: pgtype.Int4{Int32: 10, Valid: true},
			LowerType: pgtype.Inclusive, UpperType: pgtype.Exclusive, Valid: true,
		},
	}
	changes, err := assembleCatalogChanges(
		[]sqlcdb.CatalogChange{changeRow(1, "knowledge_point", "1", "upsert")},
		nil, map[int64]sqlcdb.KnowledgePoint{1: pt}, nil, catalogExtra{},
	)
	if err != nil {
		t.Fatal(err)
	}
	var snap sqlcdb.KnowledgePoint
	snapRaw, _ := json.Marshal(pt)
	if err := json.Unmarshal(snapRaw, &snap); err != nil {
		t.Fatalf("快照 marshal 形状基线: %v", err)
	}
	if string(changes[0].Payload) != string(snapRaw) {
		t.Fatalf("diff payload 应与快照 marshal 一致:\ndiff: %s\nsnap: %s", changes[0].Payload, snapRaw)
	}
}
