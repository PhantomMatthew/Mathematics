-- 薄弱知识点物化视图不再统计已归档错题（与 mistake/review/stats 的归档语义一致）。
-- 取消归档后下次刷新（stats-svc 定时 REFRESH ... CONCURRENTLY）自动恢复。
-- 定义与 000001 相同，仅 WHERE 增加 archived_at IS NULL；需重建以保持唯一索引供 CONCURRENTLY 使用。
DROP MATERIALIZED VIEW IF EXISTS mv_kp_weakness;

CREATE MATERIALIZED VIEW mv_kp_weakness AS
SELECT m.user_id,
       mk.kp_id,
       count(*)                                                       AS mistake_count,
       sum(CASE WHEN m.mastery != 'MASTERED' THEN 1 ELSE 0 END)       AS unmastered_count,
       coalesce(sum(rp.lapse_count), 0)                               AS total_lapses
FROM mistakes m
JOIN mistake_kps mk ON mk.mistake_id = m.id AND mk.deleted_at IS NULL
LEFT JOIN review_plans rp ON rp.mistake_id = m.id
WHERE m.deleted_at IS NULL AND m.archived_at IS NULL
GROUP BY m.user_id, mk.kp_id;

CREATE UNIQUE INDEX idx_mv_kp_weakness ON mv_kp_weakness(user_id, kp_id);
