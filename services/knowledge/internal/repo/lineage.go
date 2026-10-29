// Package repo 递归 CTE 脉络查询（ARCHITECTURE.md §10.2）。
// 这两条查询不走 sqlc（其静态解析器不支持递归 CTE 自引用），
// 用 pgx 原生 SQL，保持数据库单次往返。
package repo

import (
	"context"
	"fmt"

	"github.com/jackc/pgx/v5/pgxpool"
)

// LineageRow 脉络节点：知识点 + 相对根节点的深度。
type LineageRow struct {
	KpID      int64
	Depth     int
	Name      string
	Level     int16
	SubjectID int16
}

// prereqChainSQL 前置链溯源：沿 PREREQUISITE 向上递归，路径防环 + 深度保护。
// 同一知识点经多条路径可达时取最小深度（DISTINCT GROUP）。
const prereqChainSQL = `
WITH RECURSIVE prereq AS (
    SELECT e.from_kp AS kp_id, 1 AS depth, ARRAY[e.from_kp]::bigint[] AS path
    FROM knowledge_edges e
    WHERE e.to_kp = $1 AND e.type = 'PREREQUISITE' AND e.reviewed
    UNION ALL
    SELECT e.from_kp, p.depth + 1, p.path || e.from_kp
    FROM prereq p
    JOIN knowledge_edges e ON e.to_kp = p.kp_id
    WHERE e.type = 'PREREQUISITE' AND e.reviewed
      AND NOT e.from_kp = ANY(p.path)
      AND p.depth < $2
)
SELECT kp.id, kp.name, kp.level, kp.subject_id, x.depth
FROM (SELECT kp_id, min(depth) AS depth FROM prereq GROUP BY kp_id) x
JOIN knowledge_points kp ON kp.id = x.kp_id
ORDER BY x.depth DESC`

// successorChainSQL 后继应用：反向递归。
const successorChainSQL = `
WITH RECURSIVE succ AS (
    SELECT e.to_kp AS kp_id, 1 AS depth, ARRAY[e.to_kp]::bigint[] AS path
    FROM knowledge_edges e
    WHERE e.from_kp = $1 AND e.type = 'PREREQUISITE' AND e.reviewed
    UNION ALL
    SELECT e.to_kp, s.depth + 1, s.path || e.to_kp
    FROM succ s
    JOIN knowledge_edges e ON e.from_kp = s.kp_id
    WHERE e.type = 'PREREQUISITE' AND e.reviewed
      AND NOT e.to_kp = ANY(s.path)
      AND s.depth < $2
)
SELECT kp.id, kp.name, kp.level, kp.subject_id, x.depth
FROM (SELECT kp_id, min(depth) AS depth FROM succ GROUP BY kp_id) x
JOIN knowledge_points kp ON kp.id = x.kp_id
ORDER BY x.depth`

// LineageRepo 原生 SQL 查询入口。
type LineageRepo struct {
	pool *pgxpool.Pool
}

func NewLineageRepo(pool *pgxpool.Pool) *LineageRepo {
	return &LineageRepo{pool: pool}
}

func (r *LineageRepo) PrereqChain(ctx context.Context, kpID int64, maxDepth int) ([]LineageRow, error) {
	return r.queryChain(ctx, prereqChainSQL, kpID, maxDepth)
}

func (r *LineageRepo) SuccessorChain(ctx context.Context, kpID int64, maxDepth int) ([]LineageRow, error) {
	return r.queryChain(ctx, successorChainSQL, kpID, maxDepth)
}

// ancestorPathSQL 知识点祖先链（含自身），根在前叶在后，供路径拼接（GetKpPaths）。
const ancestorPathSQL = `
WITH RECURSIVE up AS (
    SELECT kp.id, kp.parent_id, kp.name, kp.subject_id, 0 AS depth, ARRAY[kp.id]::bigint[] AS path
    FROM knowledge_points kp
    WHERE kp.id = $1
    UNION ALL
    SELECT p.id, p.parent_id, p.name, p.subject_id, u.depth + 1, u.path || p.id
    FROM up u
    JOIN knowledge_points p ON p.id = u.parent_id
    WHERE NOT p.id = ANY(u.path) AND u.depth < 6
)
SELECT u.name, u.subject_id FROM up u ORDER BY u.depth DESC`

// AncestorPath 返回 kp 的祖先名称链（含自身，根在前）。kp 不存在时返回空。
func (r *LineageRepo) AncestorPath(ctx context.Context, kpID int64) (names []string, subjectID int16, err error) {
	rows, err := r.pool.Query(ctx, ancestorPathSQL, kpID)
	if err != nil {
		return nil, 0, fmt.Errorf("ancestor path: %w", err)
	}
	defer rows.Close()
	for rows.Next() {
		var name string
		if err := rows.Scan(&name, &subjectID); err != nil {
			return nil, 0, fmt.Errorf("scan: %w", err)
		}
		names = append(names, name)
	}
	return names, subjectID, rows.Err()
}

// SubjectName 学科名（路径根段）。
func (r *LineageRepo) SubjectName(ctx context.Context, subjectID int16) (string, error) {
	var name string
	err := r.pool.QueryRow(ctx, `SELECT name FROM subjects WHERE id = $1`, subjectID).Scan(&name)
	if err != nil {
		return "", fmt.Errorf("subject name: %w", err)
	}
	return name, nil
}

func (r *LineageRepo) queryChain(ctx context.Context, sql string, kpID int64, maxDepth int) ([]LineageRow, error) {
	if maxDepth <= 0 || maxDepth > 6 {
		maxDepth = 6
	}
	rows, err := r.pool.Query(ctx, sql, kpID, maxDepth)
	if err != nil {
		return nil, fmt.Errorf("chain query: %w", err)
	}
	defer rows.Close()

	var out []LineageRow
	for rows.Next() {
		var row LineageRow
		if err := rows.Scan(&row.KpID, &row.Name, &row.Level, &row.SubjectID, &row.Depth); err != nil {
			return nil, fmt.Errorf("scan: %w", err)
		}
		out = append(out, row)
	}
	return out, rows.Err()
}
