-- name: GetMistake :one
SELECT * FROM mistakes
WHERE id = $1 AND user_id = $2 AND deleted_at IS NULL;

-- name: GetMistakeForUpdate :one
-- push 裁决用：行锁防止并发 push 同一实体
SELECT id, user_id, updated_at, sync_seq, deleted_at FROM mistakes
WHERE id = $1 AND user_id = $2
FOR UPDATE;

-- name: ListMistakesBySubject :many
SELECT * FROM mistakes
WHERE user_id = $1 AND subject_id = $2 AND deleted_at IS NULL
ORDER BY created_at DESC
LIMIT $3 OFFSET $4;

-- name: ListMistakesFiltered :many
-- 统一过滤查询：subject/kp/tag/mastery/全文检索 + keyset 分页（(created_at,id) 游标）
-- $2 subject_id=0 不过滤；$3 kp_id=0 不过滤；$4 tag_id 零值 UUID 不过滤；$5 mastery 空不过滤；
-- $6 q 空串不过滤（调用方必须先转义 %/_/\，配合 ESCAPE '\' 防通配符注入）；$7/$8 keyset 游标（首页传 '+infinity'/空 UUID）
-- 检索说明：simple 分词对中文整句不断词，检索用 pg_trgm 三元组子串匹配（中文友好）；
-- zhparser 分词环境上线后可叠加 tsvector 排序（ARCHITECTURE.md §6.1）
SELECT DISTINCT m.* FROM mistakes m
LEFT JOIN mistake_kps mk ON mk.mistake_id = m.id AND mk.deleted_at IS NULL
LEFT JOIN mistake_tags mt ON mt.mistake_id = m.id AND mt.deleted_at IS NULL
LEFT JOIN tags tg ON tg.id = mt.tag_id AND tg.deleted_at IS NULL
WHERE m.user_id = $1
  AND m.deleted_at IS NULL
  AND ($2::smallint = 0 OR m.subject_id = $2)
  AND ($3::bigint = 0 OR mk.kp_id = $3)
  AND ($4::uuid = '00000000-0000-0000-0000-000000000000'::uuid OR tg.id = $4)
  AND ($5::text = '' OR m.mastery::text = $5)
  AND ($6::text = '' OR m.content->>'stem_text' ILIKE '%' || $6 || '%' ESCAPE '\'
                       OR m.content->>'analysis' ILIKE '%' || $6 || '%' ESCAPE '\')
  AND (m.created_at, m.id) < ($7::timestamptz, $8::uuid)
ORDER BY m.created_at DESC, m.id DESC
LIMIT $9;

-- name: SearchMistakes :many
-- 全文检索（tsvector，中文环境换 zhparser 配置）
SELECT *, ts_rank(search_vector, q) AS rank
FROM mistakes, to_tsquery('simple', $3) q
WHERE user_id = $1
  AND subject_id = $2
  AND deleted_at IS NULL
  AND search_vector @@ q
ORDER BY rank DESC
LIMIT $4;

-- name: InsertMistake :one
INSERT INTO mistakes (id, user_id, subject_id, content, source, difficulty, ocr_confirmed)
VALUES ($1, $2, $3, $4, $5, $6, $7)
RETURNING *;

-- name: UpdateMistakeByPush :one
-- 客户端可写字段白名单：content/source/difficulty/subject_id
-- mastery/ocr_status 由服务端流程（复习引擎/OCR）维护，客户端不可改
-- deleted_at = NULL：tombstone 复活（对齐 tags.sql UpdateTagByPush；
-- LWW 裁决客户端更新更新时同条 UPDATE 顺带摘除墓碑）
UPDATE mistakes
SET subject_id = $3, content = $4, source = $5, difficulty = $6, deleted_at = NULL,
    ocr_confirmed = ocr_confirmed OR content IS DISTINCT FROM $4::jsonb,
    ocr_status = CASE WHEN content IS DISTINCT FROM $4::jsonb THEN 'DONE'::ocr_status ELSE ocr_status END
WHERE id = $1 AND user_id = $2
RETURNING *;

-- name: SoftDeleteMistake :one
UPDATE mistakes SET deleted_at = now()
WHERE id = $1 AND user_id = $2
RETURNING id, sync_seq;

-- name: PullMistakeChanges :many
-- 同步下行主查询（SYNC_PROTOCOL.md §5.2）：
-- 窗口内同一实体只下发最新一次（DISTINCT ON），按 sync_seq 升序输出
SELECT * FROM (
    SELECT DISTINCT ON (id) *
    FROM mistakes
    WHERE user_id = $1 AND sync_seq > $2
    ORDER BY id, sync_seq DESC
) t
ORDER BY sync_seq
LIMIT $3;

-- name: MinMistakeSyncSeq :one
-- 游标过期检测（410 CURSOR_EXPIRED）：mistakes 与 tags 共用 mistake_sync_seq
-- （迁移 000002），取两侧最小值对齐 review.sql MinReviewSyncSeq 口径——
-- 只看 mistakes 会漏掉 tags 占用的更老序号，误判游标未过期
SELECT coalesce(min(s), 0)::bigint AS min_seq FROM (
    SELECT min(m.sync_seq) AS s FROM mistakes m WHERE m.user_id = $1
    UNION ALL
    SELECT min(t.sync_seq) AS s FROM tags t WHERE t.user_id = $1
) t;

-- name: ReplaceMistakeKps :exec
-- 关联随 mistake payload 内嵌同步：全量替换（先软删不在列表中的，再 upsert 新关联）
WITH incoming(kp_id) AS (
    SELECT * FROM unnest($2::bigint[])
),
to_delete AS (
    UPDATE mistake_kps mk SET deleted_at = now()
    WHERE mk.mistake_id = $1 AND mk.deleted_at IS NULL
      AND mk.kp_id NOT IN (SELECT kp_id FROM incoming)
)
INSERT INTO mistake_kps (mistake_id, kp_id, confirmed)
SELECT $1, kp_id, true FROM incoming
ON CONFLICT (mistake_id, kp_id) DO UPDATE
SET deleted_at = NULL, confirmed = EXCLUDED.confirmed;

-- name: ListMistakeKps :many
SELECT kp_id FROM mistake_kps
WHERE mistake_id = $1 AND deleted_at IS NULL;

-- name: CountUsableTags :one
-- tag_ids 归属校验：自有标签或系统预置（user_id IS NULL）且未软删。
-- 与传入去重后的个数比对，不等即含他人/已删/不存在标签（防跨用户挂标泄名）。
SELECT count(DISTINCT id) FROM tags
WHERE deleted_at IS NULL AND (user_id = $1 OR user_id IS NULL) AND id = ANY($2::uuid[]);

-- name: ReplaceMistakeTags :exec
WITH incoming(tag_id) AS (
    SELECT * FROM unnest($2::uuid[])
),
to_delete AS (
    UPDATE mistake_tags mt SET deleted_at = now()
    WHERE mt.mistake_id = $1 AND mt.deleted_at IS NULL
      AND mt.tag_id NOT IN (SELECT tag_id FROM incoming)
)
INSERT INTO mistake_tags (mistake_id, tag_id)
SELECT $1, tag_id FROM incoming
ON CONFLICT (mistake_id, tag_id) DO UPDATE SET deleted_at = NULL;

-- name: ListMistakeTags :many
-- tag 软删后关联行保留（不级联），下行 payload 侧 join 过滤已删标签（000013 决策）
SELECT mt.tag_id FROM mistake_tags mt
JOIN tags t ON t.id = mt.tag_id AND t.deleted_at IS NULL
WHERE mt.mistake_id = $1 AND mt.deleted_at IS NULL;

-- name: ConfirmMistakeOcr :one
-- OCR 确认（在线动作）：写入用户修正后内容，状态推进为 DONE
-- 过滤 deleted_at：已软删错题不可回写（删除方式统一软删，见 server.ConfirmOcr 决策注释）
UPDATE mistakes SET content = $3, ocr_status = 'DONE', ocr_confirmed = true
WHERE id = $1 AND user_id = $2 AND deleted_at IS NULL
RETURNING *;

-- name: ApplyRecognizedContent :one
-- One OCR result per mistake; user edits and confirmation are authoritative.
UPDATE mistakes
SET content = (content || $3::jsonb) ||
        CASE WHEN content ? 'images' THEN jsonb_build_object('images', content->'images') ELSE '{}'::jsonb END,
    ocr_status = 'DONE', ocr_result_applied = true
WHERE id = $1 AND user_id = $2 AND deleted_at IS NULL
  AND NOT ocr_result_applied AND NOT ocr_confirmed
RETURNING *;

-- name: GetKpStats :many
-- 知识点维度错题统计（knowledge-svc 染色/诊断用）
SELECT mk.kp_id,
       count(*)::int AS mistake_count,
       count(*) FILTER (WHERE m.mastery != 'MASTERED')::int AS unmastered_count,
       coalesce(sum(rp.lapse_count), 0)::bigint AS total_lapses
FROM mistake_kps mk
JOIN mistakes m ON m.id = mk.mistake_id
LEFT JOIN review_plans rp ON rp.mistake_id = m.id AND rp.user_id = m.user_id
WHERE m.user_id = $1
  AND m.deleted_at IS NULL
  AND mk.deleted_at IS NULL
  AND ($2::smallint = 0 OR m.subject_id = $2)
  AND (cardinality($3::bigint[]) = 0 OR mk.kp_id = ANY($3))
GROUP BY mk.kp_id;

-- name: InsertMistakeIdempotent :one
-- 跨服务创建（CreateMistake RPC）：调用方生成 UUID，重复调用返回既有记录
INSERT INTO mistakes (id, user_id, subject_id, content, source, difficulty, ocr_confirmed)
VALUES ($1, $2, $3, $4, $5, $6, true)
ON CONFLICT (id) DO NOTHING
RETURNING *;

-- name: InsertSuggestedKps :exec
-- OCR/AI 推荐知识点：未确认状态（confirmed=false），等用户确认页采纳
INSERT INTO mistake_kps (mistake_id, kp_id, confirmed)
SELECT $1, kp_id, false FROM unnest($2::bigint[]) AS kp_id
ON CONFLICT (mistake_id, kp_id) DO UPDATE SET deleted_at = NULL;

-- name: ListMistakeKpsByIDs :many
-- ListMistakes 批量回填 kp_ids：一次 IN 查询避免 N+1
-- （export worker 的 kp 过滤依赖下行 Mistake.kp_ids，单条查询版只服务 GetMistake）
SELECT mistake_id, kp_id FROM mistake_kps
WHERE mistake_id = ANY($1::uuid[]) AND deleted_at IS NULL;

-- name: ListMistakeTagsByIDs :many
-- ListMistakes 批量回填 tag_ids：口径同 ListMistakeTags（join 过滤已删标签）
SELECT mt.mistake_id, mt.tag_id FROM mistake_tags mt
JOIN tags t ON t.id = mt.tag_id AND t.deleted_at IS NULL
WHERE mt.mistake_id = ANY($1::uuid[]) AND mt.deleted_at IS NULL;
