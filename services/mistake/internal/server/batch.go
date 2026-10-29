package server

import (
	"context"
	"errors"
	"fmt"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/mistake/internal/repo/sqlcdb"
)

const maxBatchIDs = 100

// archiveEventPayload mistake.archived / mistake.unarchived 事件载荷。
type archiveEventPayload struct {
	MistakeID string `json:"mistake_id"`
	UserID    string `json:"user_id"`
	Archived  bool   `json:"archived"`
}

// publishArchiveEvent 在调用方事务内落 outbox：仅在归档状态确实变化时调用（幂等空操作不发事件）。
func (s *MistakeServer) publishArchiveEvent(ctx context.Context, tx pgx.Tx, uid, id uuid.UUID, archived bool) error {
	topic := eventbus.TopicMistakeUnarchived
	if archived {
		topic = eventbus.TopicMistakeArchived
	}
	ev, err := eventbus.NewEvent(topic, archiveEventPayload{MistakeID: id.String(), UserID: uid.String(), Archived: archived})
	if err != nil {
		return err
	}
	return s.pub.PublishTx(ctx, tx, topic, uid.String(), ev)
}

// BatchMistakeAction 逐项执行批量操作：每项独立事务，部分成功，只触达调用方自己的错题。
// 全部动作天然幂等（目标状态已满足 → status=ok, changed=false），重试安全。
// 变更会刷新错题 updated_at/sync_seq（触发器），其他设备经 sync 下行收敛；
// delete 即既有软删语义（deleted_at，下行为 delete 墓碑）。
func (s *MistakeServer) BatchMistakeAction(ctx context.Context, req *mistakev1.BatchMistakeActionRequest) (*mistakev1.BatchMistakeActionResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if len(req.Ids) == 0 {
		return nil, status.Error(codes.InvalidArgument, "VALIDATION_FAILED: ids 不能为空")
	}
	if len(req.Ids) > maxBatchIDs {
		return nil, status.Errorf(codes.ResourceExhausted, "BATCH_TOO_LARGE: 单次最多 %d 条", maxBatchIDs)
	}
	var tagID uuid.UUID
	switch req.Action {
	case "add_tag", "remove_tag":
		if tagID, err = uuid.Parse(req.TagId); err != nil {
			return nil, status.Error(codes.InvalidArgument, "VALIDATION_FAILED: "+req.Action+" 需要合法 tag_id")
		}
		if req.Action == "add_tag" {
			// 整批共用的前置条件：标签须自有/系统预置且未删，否则整请求 404
			if _, err := sqlcdb.New(s.pool).GetUsableTag(ctx, sqlcdb.GetUsableTagParams{ID: tagID, UserID: pgUUID(uid)}); err != nil {
				if errors.Is(err, pgx.ErrNoRows) {
					return nil, errTagNotFound.status()
				}
				return nil, status.Errorf(codes.Internal, "load tag: %v", err)
			}
		}
	case "archive", "unarchive", "delete":
	default:
		return nil, status.Error(codes.InvalidArgument, "VALIDATION_FAILED: action 须为 add_tag/remove_tag/archive/unarchive/delete")
	}

	resp := &mistakev1.BatchMistakeActionResponse{}
	seen := make(map[string]struct{}, len(req.Ids))
	for _, raw := range req.Ids {
		if _, dup := seen[raw]; dup {
			continue
		}
		seen[raw] = struct{}{}
		resp.Results = append(resp.Results, s.batchOne(ctx, uid, raw, req.Action, tagID))
	}
	return resp, nil
}

func (s *MistakeServer) batchOne(ctx context.Context, uid uuid.UUID, rawID, action string, tagID uuid.UUID) *mistakev1.BatchItemResult {
	res := &mistakev1.BatchItemResult{Id: rawID}
	fail := func(code, msg string) *mistakev1.BatchItemResult {
		res.Status, res.Code, res.Message = "error", code, msg
		return res
	}
	id, err := uuid.Parse(rawID)
	if err != nil {
		return fail("VALIDATION_FAILED", "invalid id")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return fail("INTERNAL", "begin tx")
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)

	// 行锁 + 归属过滤：他人/不存在的错题一律 not_found，不泄露存在性
	m, err := q.GetMistakeForUpdate(ctx, sqlcdb.GetMistakeForUpdateParams{ID: id, UserID: uid})
	if errors.Is(err, pgx.ErrNoRows) {
		res.Status = "not_found"
		return res
	}
	if err != nil {
		return fail("INTERNAL", "lock mistake")
	}
	res.SyncSeq = m.SyncSeq
	if m.DeletedAt.Valid {
		if action == "delete" { // 已删 → 幂等成功
			res.Status = "ok"
			return res
		}
		res.Status = "not_found"
		return res
	}

	var seq int64
	var changed bool
	switch action {
	case "delete":
		row, err := q.SoftDeleteMistake(ctx, sqlcdb.SoftDeleteMistakeParams{ID: id, UserID: uid})
		if err != nil {
			return fail("INTERNAL", "delete")
		}
		seq, changed = row.SyncSeq, true
	case "archive", "unarchive":
		want := action == "archive"
		if m.ArchivedAt.Valid == want {
			break
		}
		row, err := q.SetMistakeArchived(ctx, sqlcdb.SetMistakeArchivedParams{Archived: want, MistakeID: id, OwnerID: uid})
		if err != nil {
			return fail("INTERNAL", "archive")
		}
		if err := s.publishArchiveEvent(ctx, tx, uid, id, want); err != nil {
			return fail("INTERNAL", "publish archive event")
		}
		seq, changed = row.SyncSeq, true
	case "add_tag", "remove_tag":
		tags, err := q.ListMistakeTags(ctx, id)
		if err != nil {
			return fail("INTERNAL", "list tags")
		}
		has := false
		for _, t := range tags {
			if t == tagID {
				has = true
			}
		}
		if action == "add_tag" {
			if has {
				break
			}
			if len(tags) >= maxTagsPerMistake {
				return fail(errTooManyTags.Code, errTooManyTags.Msg)
			}
			if err := q.UpsertMistakeTag(ctx, sqlcdb.UpsertMistakeTagParams{MistakeID: id, TagID: tagID}); err != nil {
				return fail("INTERNAL", "add tag")
			}
		} else {
			// 即便标签已被删（has=false），也清理残留关联行；无行则空操作
			n, err := q.SoftDeleteMistakeTag(ctx, sqlcdb.SoftDeleteMistakeTagParams{MistakeID: id, TagID: tagID})
			if err != nil {
				return fail("INTERNAL", "remove tag")
			}
			if !has || n == 0 {
				break
			}
		}
		row, err := q.TouchMistake(ctx, sqlcdb.TouchMistakeParams{ID: id, UserID: uid})
		if err != nil {
			return fail("INTERNAL", "touch mistake")
		}
		seq, changed = row.SyncSeq, true
	}
	if err := tx.Commit(ctx); err != nil {
		return fail("INTERNAL", fmt.Sprintf("commit: %v", err))
	}
	res.Status, res.Changed = "ok", changed
	if changed {
		res.SyncSeq = seq
	}
	return res
}
