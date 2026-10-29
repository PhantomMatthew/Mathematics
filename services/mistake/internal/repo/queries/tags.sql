-- name: PullTagChanges :many
-- 标签下行：用户自定义标签 + 系统预置标签（user_id IS NULL）共用同一序列。
-- 不过滤 deleted_at：tombstone 必须留在序列里，由服务端转为 op="delete" 事件（§5.2）
SELECT * FROM (
    SELECT DISTINCT ON (id) *
    FROM tags
    WHERE (user_id = $1 OR user_id IS NULL) AND sync_seq > $2
    ORDER BY id, sync_seq DESC
) t
ORDER BY sync_seq
LIMIT $3;

-- name: GetTagForUpdate :one
-- push 裁决用：行锁防并发；deleted_at 参与 LWW（tombstone 复活判定，同 mistakes）
SELECT * FROM tags
WHERE id = $1 AND user_id = $2
FOR UPDATE;

-- name: IsSystemTag :one
-- 系统预置标签（user_id IS NULL）拒写判定：GetTagForUpdate 按 user_id 过滤
-- 看不到预置行，delete/update 前需单独识别以显式拒绝（而非静默 noop）
SELECT EXISTS(SELECT 1 FROM tags WHERE id = $1 AND user_id IS NULL) AS is_system;

-- name: InsertTag :one
INSERT INTO tags (id, user_id, name, type, sort_order)
VALUES ($1, $2, $3, $4, $5)
RETURNING *;

-- name: UpdateTagByPush :one
-- deleted_at = NULL：tombstone 复活（LWW 判定客户端更新更新时，同 mistakes 语义）
UPDATE tags SET name = $3, sort_order = $4, deleted_at = NULL
WHERE id = $1 AND user_id = $2
RETURNING *;

-- name: SoftDeleteTag :one
-- 标签软删（000013 起）：置 deleted_at，触发器刷新 sync_seq，
-- 下行以 op="delete" 传播到其他设备。user_id 过滤使系统预置标签天然不可删。
-- mistake_tags 关联不联动清理（同 mistakes 软删不级联的语义），读侧 join 过滤
UPDATE tags SET deleted_at = now()
WHERE id = $1 AND user_id = $2
RETURNING id, sync_seq;

-- name: LockUserTags :exec
-- 串行化同一用户的标签写（数量上限 / 重名校验需要「读后写」原子性），事务级咨询锁随事务释放
SELECT pg_advisory_xact_lock(hashtextextended('mistake-tags:' || $1::text, 0));

-- name: CountLiveUserTags :one
SELECT count(*)::int FROM tags WHERE user_id = $1 AND deleted_at IS NULL;

-- name: FindLiveTagByName :one
-- 名称大小写不敏感查重（仅与该用户自己的未删标签比较），排除自身
SELECT id FROM tags
WHERE user_id = $1 AND deleted_at IS NULL AND lower(name) = lower($2) AND id <> $3
LIMIT 1;

-- name: ListTagsWithCount :many
SELECT t.id, t.user_id, t.name, t.type, t.sort_order, t.created_at, t.updated_at, t.sync_seq,
       (SELECT count(*) FROM mistake_tags mt
          JOIN mistakes m ON m.id = mt.mistake_id AND m.user_id = $1 AND m.deleted_at IS NULL
         WHERE mt.tag_id = t.id AND mt.deleted_at IS NULL)::int AS mistake_count
FROM tags t
WHERE (t.user_id = $1 OR t.user_id IS NULL) AND t.deleted_at IS NULL
ORDER BY (t.user_id IS NULL) DESC, t.sort_order, t.created_at, t.id;

-- name: GetUsableTag :one
-- 自有或系统预置、未软删
SELECT * FROM tags
WHERE id = $1 AND deleted_at IS NULL AND (user_id = $2 OR user_id IS NULL);

-- name: GetProcessedMutation :one
-- push 幂等（SYNC_PROTOCOL.md §4.3）
SELECT mutation_id, result FROM processed_mutations
WHERE mutation_id = $1;

-- name: InsertProcessedMutation :exec
INSERT INTO processed_mutations (mutation_id, user_id, result)
VALUES ($1, $2, $3)
ON CONFLICT (mutation_id) DO NOTHING;
