// Package retention 是 mistake-svc（user_data 域）的 tombstone 物理清理实现，
// 配合 pkg/syncretention 在边界推进之后调用（SYNC_PROTOCOL.md §8.2）。
package retention

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// 每条语句只删 sync_seq ≤ floor 且软删超过保留期的行。
// 有依赖的行保留：被未删除的 mistake_tags 引用的标签、仍有复习计划/OCR/生成任务引用的错题
// （物理删除会级联删除复习计划或违反外键，属数据丢失，宁可保留 tombstone）。
var statements = []string{
	`DELETE FROM mistake_tags WHERE ctid IN (
	   SELECT ctid FROM mistake_tags
	   WHERE deleted_at IS NOT NULL AND deleted_at < $1 AND sync_seq <= $2 LIMIT $3)`,
	`DELETE FROM mistake_kps WHERE ctid IN (
	   SELECT ctid FROM mistake_kps
	   WHERE deleted_at IS NOT NULL AND deleted_at < $1 AND sync_seq <= $2 LIMIT $3)`,
	`DELETE FROM tags WHERE id IN (
	   SELECT t.id FROM tags t
	   WHERE t.deleted_at IS NOT NULL AND t.deleted_at < $1 AND t.sync_seq <= $2
	     AND NOT EXISTS (SELECT 1 FROM mistake_tags mt WHERE mt.tag_id = t.id)
	   LIMIT $3)`,
	`DELETE FROM mistakes WHERE id IN (
	   SELECT m.id FROM mistakes m
	   WHERE m.deleted_at IS NOT NULL AND m.deleted_at < $1 AND m.sync_seq <= $2
	     AND NOT EXISTS (SELECT 1 FROM review_plans rp WHERE rp.mistake_id = m.id)
	     AND NOT EXISTS (SELECT 1 FROM ocr_tasks o WHERE o.mistake_id = m.id)
	     AND NOT EXISTS (SELECT 1 FROM generation_tasks g WHERE g.mistake_id = m.id)
	   LIMIT $3)`,
}

func PurgeTombstones(ctx context.Context, pool *pgxpool.Pool, floor int64, cutoff time.Time, batch int) (int64, bool, error) {
	var total int64
	more := false
	for _, stmt := range statements {
		tag, err := pool.Exec(ctx, stmt, cutoff, floor, batch)
		if err != nil {
			return total, false, err
		}
		total += tag.RowsAffected()
		if tag.RowsAffected() >= int64(batch) {
			more = true
		}
	}
	return total, more, nil
}
