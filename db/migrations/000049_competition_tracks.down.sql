DROP TRIGGER IF EXISTS trg_competition_tags_touch ON competition_tags;
DROP TABLE IF EXISTS competition_tags;
DROP TABLE IF EXISTS user_competition_tracks;

-- 轨道节点去掉 track_id 后会变成无归属的普通知识点：先摘除其边并弃用，避免混入课内知识树。
DELETE FROM knowledge_edges
    WHERE from_kp IN (SELECT id FROM knowledge_points WHERE track_id IS NOT NULL)
       OR to_kp   IN (SELECT id FROM knowledge_points WHERE track_id IS NOT NULL);
DELETE FROM kp_mappings
    WHERE from_kp IN (SELECT id FROM knowledge_points WHERE track_id IS NOT NULL)
       OR to_kp   IN (SELECT id FROM knowledge_points WHERE track_id IS NOT NULL);
UPDATE knowledge_points SET deprecated = true WHERE track_id IS NOT NULL;

DROP INDEX IF EXISTS idx_kp_track;
ALTER TABLE knowledge_points
    DROP CONSTRAINT IF EXISTS knowledge_points_competition_level_track,
    DROP CONSTRAINT IF EXISTS knowledge_points_track_curriculum_exclusive,
    DROP COLUMN IF EXISTS competition_level,
    DROP COLUMN IF EXISTS track_id;
DROP TABLE IF EXISTS competition_tracks;
