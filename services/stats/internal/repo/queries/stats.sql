-- stats-svc 查询：只读跨服务表（mistakes / review_plans / review_logs / mv_kp_weakness，
-- 数据归属例外见 ARCHITECTURE.md §5.1）。本服务不产生任何写。

-- name: RefreshKpWeakness :exec
-- 物化视图刷新（ARCHITECTURE.md §8.3 物化视图 + 定时刷新 CONCURRENTLY，stats-svc 调度）。
-- 依赖唯一索引 idx_mv_kp_weakness(user_id, kp_id)。
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_kp_weakness;

-- name: GetOverviewCounts :one
-- 错题总量 / 已掌握 / 本周新增（本周 = date_trunc('week')，周一为起点）；不含已归档（归档＝移出当前学习集）
SELECT count(*)::int                                                  AS total_mistakes,
       count(*) FILTER (WHERE mastery = 'MASTERED')::int              AS mastered_count,
       count(*) FILTER (WHERE created_at >= date_trunc('week', now()))::int AS week_new_count
FROM mistakes
WHERE user_id = $1 AND deleted_at IS NULL AND archived_at IS NULL;

-- name: GetWeekReviewCount :one
SELECT count(*)::int
FROM review_logs
WHERE user_id = $1 AND reviewed_at >= date_trunc('week', now());

-- name: GetReviewStreak :one
-- 连续复习天数：reviewed_at 按日去重，取最新一组连续日。
-- 最近复习日是今天或昨天时 streak 生效（今天还没复习不断 streak），否则为 0。
-- 无任何复习记录时返回空集（handler 按 0 处理）。
WITH days AS (
    SELECT DISTINCT reviewed_at::date AS d
    FROM review_logs
    WHERE user_id = $1
),
grp AS (
    -- 连续日的 d - 行号 为同一常量，借此分组
    SELECT d, d - (ROW_NUMBER() OVER (ORDER BY d))::int AS g
    FROM days
),
latest AS (
    SELECT g, max(d) AS last_day
    FROM grp
    GROUP BY g
    ORDER BY last_day DESC
    LIMIT 1
)
SELECT CASE WHEN latest.last_day >= CURRENT_DATE - 1
            THEN (SELECT count(*)::int FROM grp WHERE grp.g = latest.g)
            ELSE 0
       END AS streak_days
FROM latest;

-- name: ListKpWeakness :many
-- 薄弱知识点：mv_kp_weakness JOIN knowledge_points 取名，
-- weakness_score = unmastered_count*2 + total_lapses 降序。
-- subject_id 传 0 表示不过滤。
SELECT w.kp_id,
       kp.name                      AS kp_name,
       w.mistake_count::int         AS mistake_count,
       w.unmastered_count::int      AS unmastered_count,
       w.total_lapses::bigint       AS total_lapses,
       (w.unmastered_count * 2 + w.total_lapses)::float8 AS weakness_score
FROM mv_kp_weakness w
JOIN knowledge_points kp ON kp.id = w.kp_id
WHERE w.user_id = $1
  AND ($2::smallint = 0 OR kp.subject_id = $2)
ORDER BY weakness_score DESC, w.kp_id
LIMIT $3;

-- name: GetDailyTrend :many
-- 按日聚合趋势。$2 = 天数窗口（week=7 / month=30 / quarter=90，含今天），$3 = subject_id（0=全部）。
-- mastered 列为精确口径：当前 mastery='MASTERED' 且 mastery_changed_at（掌握度达成时间，
-- 由 review-svc 在掌握度变化时维护，见迁移 000010）落在当日的错题数。
WITH days AS (
    SELECT generate_series(CURRENT_DATE - ($2::int - 1), CURRENT_DATE, interval '1 day')::date AS d
),
new AS (
    SELECT m.created_at::date AS d, count(*)::int AS c
    FROM mistakes m
    WHERE m.user_id = $1 AND m.deleted_at IS NULL AND m.archived_at IS NULL
      AND ($3::smallint = 0 OR m.subject_id = $3)
      AND m.created_at::date >= CURRENT_DATE - ($2::int - 1)
    GROUP BY 1
),
reviewed AS (
    SELECT rl.reviewed_at::date AS d, count(*)::int AS c
    FROM review_logs rl
    WHERE rl.user_id = $1
      AND rl.reviewed_at::date >= CURRENT_DATE - ($2::int - 1)
    GROUP BY 1
),
mastered AS (
    SELECT mm.mastery_changed_at::date AS d, count(*)::int AS c
    FROM mistakes mm
    WHERE mm.user_id = $1 AND mm.deleted_at IS NULL AND mm.archived_at IS NULL AND mm.mastery = 'MASTERED'
      AND ($3::smallint = 0 OR mm.subject_id = $3)
      AND mm.mastery_changed_at::date >= CURRENT_DATE - ($2::int - 1)
    GROUP BY 1
)
SELECT days.d                          AS day,
       coalesce(new.c, 0)      AS new_mistakes,
       coalesce(reviewed.c, 0) AS reviewed,
       coalesce(mastered.c, 0) AS mastered
FROM days
LEFT JOIN new      ON new.d = days.d
LEFT JOIN reviewed ON reviewed.d = days.d
LEFT JOIN mastered ON mastered.d = days.d
ORDER BY days.d;
