-- ========== 目录数据 ==========

-- name: ListSubjects :many
SELECT * FROM subjects ORDER BY sort_order;

-- name: GetSubject :one
SELECT * FROM subjects WHERE id = $1;

-- name: ListPointsBySubject :many
-- 课内知识树：竞赛轨道节点（track_id 非空）走 GetCompetitionTree，不混入
SELECT * FROM knowledge_points
WHERE subject_id = $1 AND track_id IS NULL
ORDER BY level, sort_order;

-- name: GetPoint :one
SELECT * FROM knowledge_points WHERE id = $1;

-- name: ListPrereqEdges :many
-- 直接前置（只取已审核边，SEED_FORMAT.md §4）
SELECT kp.* FROM knowledge_edges e
JOIN knowledge_points kp ON kp.id = e.from_kp
WHERE e.to_kp = $1 AND e.type = 'PREREQUISITE' AND e.reviewed
ORDER BY e.weight DESC;

-- name: ListSuccessorEdges :many
SELECT kp.* FROM knowledge_edges e
JOIN knowledge_points kp ON kp.id = e.to_kp
WHERE e.from_kp = $1 AND e.reviewed
ORDER BY e.weight DESC;

-- ========== 脉络查询说明 ==========
-- PrereqChain / SuccessorChain 为递归 CTE（ARCHITECTURE.md §10.2），
-- 因 sqlc 静态解析器不支持递归 CTE 自引用，在 repo/lineage.go 中以 pgx 原生 SQL 实现。

-- ========== catalog 同步（全局版本号制，SYNC_PROTOCOL.md §5.3） ==========

-- name: GetCatalogVersion :one
SELECT version FROM catalog_meta WHERE id = 1;

-- name: CatalogSnapshotPoints :many
SELECT * FROM knowledge_points WHERE NOT deprecated AND track_id IS NULL ORDER BY id;

-- name: CatalogSnapshotEdges :many
-- 任一端点是竞赛轨道节点的边归 competition_edges 下发
SELECT e.* FROM knowledge_edges e
WHERE e.reviewed
  AND NOT EXISTS (
      SELECT 1 FROM knowledge_points k
      WHERE k.id IN (e.from_kp, e.to_kp) AND k.track_id IS NOT NULL)
ORDER BY e.id;

-- ========== catalog 增量 diff（catalog_changes 变更日志，000014） ==========

-- name: CatalogChangesCoverage :one
-- 覆盖检测：(N, 当前] 区间内有日志的变更版本数；等于 当前-N 时日志完整，
-- 否则（裁剪/断层/旧库无日志）调用方回退全量快照。
SELECT COUNT(DISTINCT version) FROM catalog_changes WHERE version > $1;

-- name: CatalogChangesSince :many
-- 同实体多行去重取最终态（版本高者胜；同版本 id 大者胜）
SELECT DISTINCT ON (entity_type, entity_id) *
FROM catalog_changes
WHERE version > $1
ORDER BY entity_type, entity_id, version DESC, id DESC;

-- name: CatalogPointsByIDs :many
SELECT * FROM knowledge_points WHERE id = ANY($1::bigint[]) ORDER BY id;

-- name: CatalogEdgesByIDs :many
SELECT * FROM knowledge_edges WHERE id = ANY($1::bigint[]) ORDER BY id;

-- name: CatalogSubjectsByIDs :many
SELECT * FROM subjects WHERE id = ANY($1::smallint[]) ORDER BY id;

-- ========== 多教材版本（000023） ==========

-- name: ListCurricula :many
SELECT * FROM curricula ORDER BY subject_id, sort_order, id;

-- name: ListCurriculaBySubject :many
SELECT * FROM curricula WHERE subject_id = $1 ORDER BY sort_order, id;

-- name: GetCurriculum :one
SELECT * FROM curricula WHERE id = $1;

-- name: ListPointsBySubjectCurriculum :many
SELECT * FROM knowledge_points
WHERE subject_id = $1 AND curriculum_id = $2 AND track_id IS NULL
ORDER BY level, sort_order;

-- name: CatalogSnapshotCurricula :many
SELECT * FROM curricula ORDER BY id;

-- name: CatalogSnapshotMappings :many
SELECT * FROM kp_mappings ORDER BY id;

-- name: CatalogCurriculaByIDs :many
SELECT * FROM curricula WHERE id = ANY($1::smallint[]) ORDER BY id;

-- name: CatalogMappingsByIDs :many
SELECT * FROM kp_mappings WHERE id = ANY($1::bigint[]) ORDER BY id;

-- name: GetUserCurriculum :one
SELECT c.* FROM user_curricula uc
JOIN curricula c ON c.id = uc.curriculum_id
WHERE uc.user_id = $1 AND uc.subject_id = $2 AND NOT c.deprecated;

-- name: ListUserCurricula :many
SELECT uc.subject_id, uc.curriculum_id, uc.updated_at FROM user_curricula uc
JOIN curricula c ON c.id = uc.curriculum_id
WHERE uc.user_id = $1 AND NOT c.deprecated
ORDER BY uc.subject_id;

-- name: UpsertUserCurriculum :exec
INSERT INTO user_curricula (user_id, subject_id, curriculum_id)
VALUES ($1, $2, $3)
ON CONFLICT (user_id, subject_id) DO UPDATE
SET curriculum_id = EXCLUDED.curriculum_id, updated_at = now();

-- name: DeleteUserCurriculum :exec
DELETE FROM user_curricula WHERE user_id = $1 AND subject_id = $2;

-- name: ListKpMappings :many
-- 跨版本映射按对称处理：只存一个方向，两个方向都能查到对端知识点（跳过已废弃的对端）
SELECT kp.*, m.relation AS mapping_relation, m.weight AS mapping_weight
FROM kp_mappings m
JOIN knowledge_points kp ON kp.id = CASE WHEN m.from_kp = $1 THEN m.to_kp ELSE m.from_kp END
WHERE (m.from_kp = $1 OR m.to_kp = $1) AND NOT kp.deprecated
ORDER BY (m.relation = 'EQUIVALENT') DESC, m.weight DESC, kp.id;

-- ========== 竞赛轨道（000049） ==========

-- name: CatalogSnapshotTracks :many
SELECT * FROM competition_tracks ORDER BY id;

-- name: CatalogSnapshotCompetitionNodes :many
SELECT * FROM knowledge_points WHERE NOT deprecated AND track_id IS NOT NULL ORDER BY id;

-- name: CatalogSnapshotCompetitionEdges :many
SELECT e.* FROM knowledge_edges e
WHERE e.reviewed
  AND EXISTS (
      SELECT 1 FROM knowledge_points k
      WHERE k.id IN (e.from_kp, e.to_kp) AND k.track_id IS NOT NULL)
ORDER BY e.id;

-- name: ListCompetitionTracksBySubject :many
-- subject_id = 0 返回全部学科的轨道
SELECT * FROM competition_tracks
WHERE NOT deprecated AND (sqlc.arg(subject_id)::smallint = 0 OR subject_id = sqlc.arg(subject_id)::smallint)
ORDER BY subject_id, sort_order, id;

-- name: ListUserCompetitionTrackIDs :many
SELECT track_id FROM user_competition_tracks WHERE user_id = $1 ORDER BY track_id;

-- name: UpsertUserCompetitionTrack :exec
INSERT INTO user_competition_tracks (user_id, track_id) VALUES ($1, $2)
ON CONFLICT (user_id, track_id) DO NOTHING;

-- name: DeleteUserCompetitionTrack :exec
DELETE FROM user_competition_tracks WHERE user_id = $1 AND track_id = $2;

-- name: ListCompetitionNodesByTrack :many
SELECT * FROM knowledge_points
WHERE track_id = $1 AND NOT deprecated
ORDER BY level, sort_order, id;

-- name: ListCompetitionEdgesByTrack :many
-- 只取已审核边（与 catalog 口径一致）；crosses_curriculum = 一端为课内节点
SELECT e.id, e.from_kp, e.to_kp, e.type, e.weight,
       f.name AS from_name, t.name AS to_name,
       (f.track_id IS NULL OR t.track_id IS NULL)::boolean AS crosses_curriculum
FROM knowledge_edges e
JOIN knowledge_points f ON f.id = e.from_kp
JOIN knowledge_points t ON t.id = e.to_kp
WHERE e.reviewed AND NOT f.deprecated AND NOT t.deprecated
  AND (f.track_id = $1 OR t.track_id = $1)
ORDER BY e.id;

-- name: ListCompetitionTagsPage :many
-- 用户侧词表：排除 disabled 与已弃用；stages 与开放学段有交集；按 (sort_order, id) 游标分页
SELECT * FROM competition_tags
WHERE visibility <> 'disabled' AND NOT deprecated
  AND (sqlc.arg(subject_id)::smallint = 0 OR subject_id = sqlc.arg(subject_id)::smallint)
  AND (sqlc.arg(facet)::text = '' OR facet = sqlc.arg(facet)::text)
  AND stages && sqlc.arg(stages)::text[]
  AND (sort_order, id) > (sqlc.arg(after_sort_order)::smallint, sqlc.arg(after_id)::integer)
ORDER BY sort_order, id
LIMIT sqlc.arg(lim)::integer;

-- name: ListCompetitionTagsUpdatedAfter :many
-- 内部镜像（mistake-svc）：全部标签，含已弃用与 disabled；按 (updated_at, id) 游标分页
SELECT * FROM competition_tags
WHERE (updated_at, id) > (sqlc.arg(after_updated_at)::timestamptz, sqlc.arg(after_id)::integer)
ORDER BY updated_at, id
LIMIT sqlc.arg(lim)::integer;

-- name: GetUserGrade :one
SELECT grade FROM users WHERE id = $1;
