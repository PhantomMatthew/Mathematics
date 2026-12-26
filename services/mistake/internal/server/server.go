// Package server 实现 MistakeService gRPC 接口。
// 同步语义见 SYNC_PROTOCOL.md v1.0；裁决纯逻辑在 internal/syncx。
package server

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"strings"
	"time"
	"unicode"

	"github.com/google/uuid"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/pkg/syncguard"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/types/known/structpb"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	llmgatewayv1 "github.com/phantommatthew/mathematics/gen/llmgateway/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/repo/sqlcdb"
	"github.com/phantommatthew/mathematics/services/mistake/internal/syncx"
)

const (
	maxPushBatch = 200 // SYNC_PROTOCOL.md §4.1
	maxPullLimit = 500 // §5.2
)

type mnemonicKnowledge interface {
	MnemonicContext(ctx context.Context, kpID int64) (*knowledgev1.MnemonicContext, error)
}

type MistakeServer struct {
	mistakev1.UnimplementedMistakeServiceServer
	pool        *pgxpool.Pool
	pub         *outbox.Publisher
	learningLLM llmgatewayv1.LLMGatewayServiceClient
	tagMirror   competitionTagMirror
	knowledge   mnemonicKnowledge
}

func (s *MistakeServer) WithLearningAI(client llmgatewayv1.LLMGatewayServiceClient) *MistakeServer {
	s.learningLLM = client
	return s
}

func (s *MistakeServer) WithMnemonicKnowledge(client mnemonicKnowledge) *MistakeServer {
	s.knowledge = client
	return s
}

func NewMistakeServer(pool *pgxpool.Pool) *MistakeServer {
	return &MistakeServer{pool: pool, pub: outbox.NewPublisher()}
}

// userID 从 gRPC metadata 取网关注入的用户身份。
// userID 取已鉴权用户（拦截器注入；开发模式回退 x-user-id，见 pkg/auth）。
func userID(ctx context.Context) (uuid.UUID, error) {
	return auth.UserIDFromContext(ctx)
}

// ---- push payload 结构（payload 为全量实体字段，§4.1） ----

type mistakePayload struct {
	SubjectID  int16           `json:"subject_id"`
	Content    json.RawMessage `json:"content"`
	Source     *string         `json:"source"`
	Difficulty *int16          `json:"difficulty"`
	KpIDs      []int64         `json:"kp_ids"`
	TagIDs     []uuid.UUID     `json:"tag_ids"`
	// Archived 缺省（nil）= 不改动归档状态：旧客户端的全量 push 不会误取消归档
	Archived *bool `json:"archived"`
	// Provenance 缺省（nil）= 不改出处。显式 null 清空，对象经校验后写入。
	Provenance json.RawMessage `json:"provenance,omitempty"`
}

type tagPayload struct {
	Name      string `json:"name"`
	Type      string `json:"type"`
	SortOrder int32  `json:"sort_order"`
}

// mistakeCreatedPayload mistake.created 事件载荷（→ ocr-svc 触发识别）。
// user_id 必填：ocr-svc 写 ocr_tasks.user_id 冗余列（不再回查 mistakes）。
type mistakeCreatedPayload struct {
	MistakeID string `json:"mistake_id"`
	UserID    string `json:"user_id"`
	ImageURL  string `json:"image_url"`
	SubjectID int16  `json:"subject_id"`
}

// mistakeConfirmedPayload mistake.confirmed 事件载荷（→ review-svc 建复习计划）。
// user_id 必填：review-svc 以 (user_id, mistake_id) 为幂等键建计划。
type mistakeConfirmedPayload struct {
	MistakeID string `json:"mistake_id"`
	UserID    string `json:"user_id"`
}

// firstImage 取 content.images 第一张（拍照录入的原始图片，ocr-svc 输入）。
func firstImage(content json.RawMessage) string {
	var c struct {
		Images []string `json:"images"`
	}
	if json.Unmarshal(content, &c) == nil && len(c.Images) > 0 {
		return c.Images[0]
	}
	return ""
}

// ================= SyncPush =================

func (s *MistakeServer) SyncPush(ctx context.Context, req *mistakev1.SyncPushRequest) (*mistakev1.SyncPushResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if len(req.Mutations) > maxPushBatch {
		return nil, status.Error(codes.ResourceExhausted, "BATCH_TOO_LARGE: max 200 mutations")
	}

	resp := &mistakev1.SyncPushResponse{
		Results:    make([]*mistakev1.MutationResult, 0, len(req.Mutations)),
		ServerTime: timestamppb.Now(),
	}
	for _, m := range req.Mutations {
		resp.Results = append(resp.Results, s.processMutation(ctx, uid, m))
	}
	return resp, nil
}

// processMutation 逐条处理：每条独立事务、独立裁决（§4.2），一条失败不影响其他。
func (s *MistakeServer) processMutation(ctx context.Context, uid uuid.UUID, m *mistakev1.Mutation) *mistakev1.MutationResult {
	mutationID, err := uuid.Parse(m.MutationId)
	if err != nil {
		return errResult(m, "VALIDATION_FAILED", "invalid mutation_id")
	}

	// 幂等：命中已处理记录直接返回首次结果（§4.3）
	q := sqlcdb.New(s.pool)
	if prev, err := q.GetProcessedMutation(ctx, mutationID); err == nil {
		var stored mistakev1.MutationResult
		if json.Unmarshal(prev.Result, &stored) == nil {
			if stored.Status == "applied" {
				stored.Status = "duplicate"
			}
			return &stored
		}
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return errResult(m, "INTERNAL", "begin tx")
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)

	var result *mistakev1.MutationResult
	switch m.EntityType {
	case "mistake":
		result = s.applyMistakeMutation(ctx, tx, tq, uid, m)
	case "tag":
		result = s.applyTagMutation(ctx, tq, uid, m)
	default:
		result = errResult(m, "VALIDATION_FAILED", "unknown entity_type: "+m.EntityType)
	}

	// 结果落幂等表（error 也记录，客户端重试得到一致响应）
	if raw, err := json.Marshal(result); err == nil {
		_ = tq.InsertProcessedMutation(ctx, sqlcdb.InsertProcessedMutationParams{
			MutationID: mutationID,
			UserID:     uid,
			Result:     raw,
		})
	}

	if result.Status == "applied" || result.Status == "conflict" || result.Status == "duplicate" {
		if err := tx.Commit(ctx); err != nil {
			return errResult(m, "INTERNAL", "commit tx")
		}
	}
	return result
}

func (s *MistakeServer) applyMistakeMutation(ctx context.Context, tx pgx.Tx, q *sqlcdb.Queries, uid uuid.UUID, m *mistakev1.Mutation) *mistakev1.MutationResult {
	entityID, err := uuid.Parse(m.EntityId)
	if err != nil {
		return errResult(m, "VALIDATION_FAILED", "invalid entity_id")
	}
	if m.ClientUpdatedAt == nil || m.ClientUpdatedAt.CheckValid() != nil {
		return errResult(m, "VALIDATION_FAILED", "valid client_updated_at required")
	}
	clientTime := m.ClientUpdatedAt.AsTime()
	serverNow := time.Now()

	existing, err := q.GetMistakeForUpdate(ctx, sqlcdb.GetMistakeForUpdateParams{ID: entityID, UserID: uid})
	notFound := errors.Is(err, pgx.ErrNoRows)
	if err != nil && !notFound {
		return errResult(m, "INTERNAL", "lock entity")
	}

	verdict := syncx.Adjudicate(!notFound, !notFound && existing.DeletedAt.Valid,
		ternaryTime(notFound, existing.UpdatedAt), clientTime, serverNow, m.Op, existing.SyncSeq, m.BaseSeq)

	switch verdict {
	case syncx.VerdictNoop:
		return &mistakev1.MutationResult{MutationId: m.MutationId, Status: "applied", EntityId: m.EntityId}
	case syncx.VerdictConflict:
		if notFound || existing.DeletedAt.Valid {
			return errResult(m, "VALIDATION_FAILED", "client_updated_at is in the future")
		}
		full, err := q.GetMistake(ctx, sqlcdb.GetMistakeParams{ID: entityID, UserID: uid})
		if err != nil {
			return errResult(m, "INTERNAL", "load server version")
		}
		// server_version 走 protojson（§3.3：RFC3339 时间字符串 + 枚举名，snake_case 键）
		kps, err := q.ListMistakeKps(ctx, entityID)
		if err != nil {
			return errResult(m, "INTERNAL", "load server knowledge points")
		}
		tags, err := q.ListMistakeTags(ctx, entityID)
		if err != nil {
			return errResult(m, "INTERNAL", "load server tags")
		}
		raw, err := syncPayloadJSON.Marshal(mistakeToProto(full, kps, tags))
		if err != nil {
			return errResult(m, "INTERNAL", "marshal server version")
		}
		return &mistakev1.MutationResult{
			MutationId: m.MutationId, Status: "conflict", EntityId: m.EntityId,
			SyncSeq: full.SyncSeq, ServerVersion: raw,
		}
	}

	// VerdictApply
	var p mistakePayload
	if m.Op != "delete" {
		if err := json.Unmarshal(m.Payload, &p); err != nil {
			return errResult(m, "VALIDATION_FAILED", "payload: "+err.Error())
		}
		if len(p.Content) == 0 {
			return errResult(m, "VALIDATION_FAILED", "content required")
		}
		if distinctTagCount(p.TagIDs) > maxTagsPerMistake {
			return errResult(m, errTooManyTags.Code, errTooManyTags.Msg)
		}
		if _, _, err := provenanceUpdate(p.Provenance); err != nil {
			return errResult(m, "VALIDATION_FAILED", "invalid provenance")
		}
	}

	var seq int64
	switch m.Op {
	case "create":
		if notFound {
			var content struct {
				StemText string `json:"stem_text"`
			}
			_ = json.Unmarshal(p.Content, &content)
			stem := normalizedDuplicateStemText(content.StemText)
			if stem != "" && !generatedMistakeSource(p.Source) {
				if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1,35))`, uid.String()); err != nil {
					return errResult(m, "INTERNAL", "lock duplicate import")
				}
				duplicate, duplicateErr := q.FindDuplicateMistake(ctx, sqlcdb.FindDuplicateMistakeParams{
					UserID: uid, SubjectID: p.SubjectID, ID: entityID, Stem: stem,
				})
				if duplicateErr == nil {
					kps, err := q.ListMistakeKps(ctx, duplicate.ID)
					if err != nil {
						return errResult(m, "INTERNAL", "load duplicate knowledge points")
					}
					tags, err := q.ListMistakeTags(ctx, duplicate.ID)
					if err != nil {
						return errResult(m, "INTERNAL", "load duplicate tags")
					}
					raw, err := syncPayloadJSON.Marshal(mistakeToProto(duplicate, kps, tags))
					if err != nil {
						return errResult(m, "INTERNAL", "marshal duplicate server version")
					}
					return &mistakev1.MutationResult{
						MutationId: m.MutationId, Status: "duplicate", EntityId: duplicate.ID.String(),
						SyncSeq: duplicate.SyncSeq, ServerVersion: raw, Code: "DUPLICATE_MISTAKE",
						Message: "duplicate question; existing mistake returned",
					}
				}
				if !errors.Is(duplicateErr, pgx.ErrNoRows) {
					return errResult(m, "INTERNAL", "find duplicate import")
				}
			}
		}
		if !notFound && existing.DeletedAt.Valid {
			// 撞既有 tombstone（PK 冲突）：裁决已判 Apply（客户端更新更新），
			// 转 update 语义复活而非报 INTERNAL（UpdateMistakeByPush 顺带摘 deleted_at）。
			// 不重发 mistake.created：复活走 update 语义，OCR 已在首次创建时完成。
			row, err := q.UpdateMistakeByPush(ctx, updateMistakeParams(entityID, uid, p))
			if err != nil {
				return errResult(m, "INTERNAL", "resurrect: "+err.Error())
			}
			seq = row.SyncSeq
			break
		}
		row, err := q.InsertMistake(ctx, insertMistakeParams(entityID, uid, p))
		if err != nil {
			return errResult(m, "INTERNAL", "insert: "+err.Error())
		}
		seq = row.SyncSeq
		// 同事务 outbox 落 mistake.created → ocr-svc 触发识别（§5.3/§5.4）；
		// 事件插入失败则整体回滚，保证「写库成功 ⇒ 事件必达」
		ev, err := eventbus.NewEvent(eventbus.TopicMistakeCreated, mistakeCreatedPayload{
			MistakeID: entityID.String(),
			UserID:    uid.String(),
			ImageURL:  firstImage(p.Content),
			SubjectID: p.SubjectID,
		})
		if err != nil {
			return errResult(m, "INTERNAL", "build event: "+err.Error())
		}
		if err := s.pub.PublishTx(ctx, tx, eventbus.TopicMistakeCreated, uid.String(), ev); err != nil {
			return errResult(m, "INTERNAL", "publish event: "+err.Error())
		}
		if firstImage(p.Content) == "" {
			if err := publishConfirmed(ctx, tx, uid, entityID); err != nil {
				return errResult(m, "INTERNAL", "publish confirmed: "+err.Error())
			}
		}
	case "update":
		row, err := q.UpdateMistakeByPush(ctx, updateMistakeParams(entityID, uid, p))
		if err != nil {
			if errors.Is(err, pgx.ErrNoRows) { // 并发下实体被删
				return errResult(m, "CONFLICT_DELETED", "entity deleted on server")
			}
			return errResult(m, "INTERNAL", "update: "+err.Error())
		}
		seq = row.SyncSeq
	case "delete":
		row, err := q.SoftDeleteMistake(ctx, sqlcdb.SoftDeleteMistakeParams{ID: entityID, UserID: uid})
		if err != nil {
			return errResult(m, "INTERNAL", "delete: "+err.Error())
		}
		seq = row.SyncSeq
	default:
		return errResult(m, "VALIDATION_FAILED", "unknown op: "+m.Op)
	}

	if m.Op != "delete" {
		// tag 归属校验：只允许自有/系统预置/未软删标签（防跨用户挂标——
		// 挂他人标签后经 ListMistakeTags 可读出标签名，且污染对方使用统计）
		if len(p.TagIDs) > 0 {
			dedup := make(map[uuid.UUID]struct{}, len(p.TagIDs))
			for _, t := range p.TagIDs {
				dedup[t] = struct{}{}
			}
			usable, err := q.CountUsableTags(ctx, sqlcdb.CountUsableTagsParams{UserID: pgUUID(uid), Column2: p.TagIDs})
			if err != nil {
				return errResult(m, "INTERNAL", "validate tags: "+err.Error())
			}
			if int(usable) != len(dedup) {
				return errResult(m, "VALIDATION_FAILED", "tag_ids 含不存在/已删除/无权使用的标签")
			}
		}
		if err := q.ReplaceMistakeKps(ctx, sqlcdb.ReplaceMistakeKpsParams{MistakeID: entityID, Column2: p.KpIDs}); err != nil {
			return errResult(m, "INTERNAL", "replace kps: "+err.Error())
		}
		if err := q.ReplaceMistakeTags(ctx, sqlcdb.ReplaceMistakeTagsParams{MistakeID: entityID, Column2: p.TagIDs}); err != nil {
			return errResult(m, "INTERNAL", "replace tags: "+err.Error())
		}
		if p.Archived != nil {
			// 仅状态变化时才写；同事务内再次刷新 sync_seq，返回给客户端的是最终序号
			row, err := q.SetMistakeArchived(ctx, sqlcdb.SetMistakeArchivedParams{Archived: *p.Archived, MistakeID: entityID, OwnerID: uid})
			if err != nil && !errors.Is(err, pgx.ErrNoRows) {
				return errResult(m, "INTERNAL", "set archived: "+err.Error())
			}
			if err == nil {
				seq = row.SyncSeq
				if err := s.publishArchiveEvent(ctx, tx, uid, entityID, *p.Archived); err != nil {
					return errResult(m, "INTERNAL", "publish archive event: "+err.Error())
				}
			}
		}
	}
	return &mistakev1.MutationResult{MutationId: m.MutationId, Status: "applied", EntityId: m.EntityId, SyncSeq: seq}
}

func (s *MistakeServer) applyTagMutation(ctx context.Context, q *sqlcdb.Queries, uid uuid.UUID, m *mistakev1.Mutation) *mistakev1.MutationResult {
	entityID, err := uuid.Parse(m.EntityId)
	if err != nil {
		return errResult(m, "VALIDATION_FAILED", "invalid entity_id")
	}
	if m.ClientUpdatedAt == nil || m.ClientUpdatedAt.CheckValid() != nil {
		return errResult(m, "VALIDATION_FAILED", "valid client_updated_at required")
	}
	clientTime := m.ClientUpdatedAt.AsTime()
	serverNow := time.Now()

	// create/update 需要「计数/查重 → 写入」原子：先取用户级咨询锁，再取行锁（与 REST 路径同序，避免死锁）
	if m.Op == "create" || m.Op == "update" {
		if err := q.LockUserTags(ctx, uid.String()); err != nil {
			return errResult(m, "INTERNAL", "lock user tags")
		}
	}
	existing, err := q.GetTagForUpdate(ctx, sqlcdb.GetTagForUpdateParams{ID: entityID, UserID: pgUUID(uid)})
	notFound := errors.Is(err, pgx.ErrNoRows)
	if err != nil && !notFound {
		return errResult(m, "INTERNAL", "lock entity")
	}

	// 系统预置标签（user_id IS NULL）按 user_id 过滤后不可见；对其写操作显式拒绝，
	// 避免 delete 走 VerdictNoop 被客户端当作已删（预置标签是全用户共享数据）
	if notFound && m.Op != "create" {
		isSystem, err := q.IsSystemTag(ctx, entityID)
		if err != nil {
			return errResult(m, "INTERNAL", "check system tag")
		}
		if isSystem {
			return errResult(m, "VALIDATION_FAILED", "system preset tag is read-only")
		}
	}

	verdict := syncx.Adjudicate(!notFound, !notFound && existing.DeletedAt.Valid,
		ternaryTime(notFound, existing.UpdatedAt), clientTime, serverNow, m.Op, existing.SyncSeq, m.BaseSeq)

	if verdict == syncx.VerdictNoop {
		return &mistakev1.MutationResult{MutationId: m.MutationId, Status: "applied", EntityId: m.EntityId}
	}
	if verdict == syncx.VerdictConflict {
		if notFound {
			return errResult(m, "VALIDATION_FAILED", "client_updated_at is in the future")
		}
		raw, err := json.Marshal(existing)
		if err != nil {
			return errResult(m, "INTERNAL", "marshal tag server version")
		}
		return &mistakev1.MutationResult{
			MutationId: m.MutationId, Status: "conflict", EntityId: m.EntityId,
			SyncSeq: existing.SyncSeq, ServerVersion: raw,
		}
	}

	var p tagPayload
	if m.Op != "delete" {
		if err := json.Unmarshal(m.Payload, &p); err != nil {
			return errResult(m, "VALIDATION_FAILED", "payload: "+err.Error())
		}
		if competition.IsReservedTagType(p.Type) {
			return errResult(m, "VALIDATION_FAILED", "reserved tag type")
		}
		if p.Name == "" {
			return errResult(m, "VALIDATION_FAILED", "name required")
		}
		if p.Type == "" {
			p.Type = "CUSTOM"
		}
		// 与 REST 同一套规则：名称合法 / 每用户上限 / 大小写不敏感去重。
		// 存量非法旧名在「名称未变」的更新（如仅改排序）中放行，避免老数据无法再编辑。
		alive := !notFound && !existing.DeletedAt.Valid
		if !(m.Op == "update" && alive && existing.Name == p.Name) {
			name, err := checkTagWrite(ctx, q, uid, entityID, p.Name, alive)
			if err != nil {
				var re *ruleError
				if errors.As(err, &re) {
					return errResult(m, re.Code, re.Msg)
				}
				return errResult(m, "INTERNAL", err.Error())
			}
			p.Name = name
		}
	}

	var seq int64
	switch m.Op {
	case "create":
		if !notFound && existing.DeletedAt.Valid {
			// 撞既有 tombstone：裁决已判 Apply，转复活（同 mistakes），不报 PK 冲突
			row, err := q.UpdateTagByPush(ctx, sqlcdb.UpdateTagByPushParams{
				ID: entityID, UserID: pgUUID(uid), Name: p.Name, SortOrder: p.SortOrder,
			})
			if err != nil {
				return errResult(m, "INTERNAL", "resurrect tag: "+err.Error())
			}
			seq = row.SyncSeq
			break
		}
		row, err := q.InsertTag(ctx, sqlcdb.InsertTagParams{
			ID: entityID, UserID: pgtype.UUID{Bytes: uid, Valid: true},
			Name: p.Name, Type: p.Type, SortOrder: p.SortOrder,
		})
		if err != nil {
			return errResult(m, "INTERNAL", "insert tag: "+err.Error())
		}
		seq = row.SyncSeq
	case "update":
		row, err := q.UpdateTagByPush(ctx, sqlcdb.UpdateTagByPushParams{
			ID: entityID, UserID: pgUUID(uid), Name: p.Name, SortOrder: p.SortOrder,
		})
		if err != nil {
			return errResult(m, "INTERNAL", "update tag: "+err.Error())
		}
		seq = row.SyncSeq
	case "delete":
		// 删除 = 软删标签 + 从错题摘除关联（刷新受影响错题版本，其他设备下行可见）
		delSeq, _, err := softDeleteTagAndDetach(ctx, q, uid, entityID)
		if err != nil {
			return errResult(m, "INTERNAL", "delete tag: "+err.Error())
		}
		seq = delSeq
	default:
		return errResult(m, "VALIDATION_FAILED", "unknown op: "+m.Op)
	}
	return &mistakev1.MutationResult{MutationId: m.MutationId, Status: "applied", EntityId: m.EntityId, SyncSeq: seq}
}

// ================= SyncPull =================

func (s *MistakeServer) SyncPull(ctx context.Context, req *mistakev1.SyncPullRequest) (*mistakev1.SyncPullResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	limit := req.Limit
	if limit <= 0 || limit > maxPullLimit {
		limit = maxPullLimit
	}

	tx, floor, err := syncguard.BeginPull(ctx, s.pool, "mistake_sync_seq", "user_data")
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin pull: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	if req.Cursor > 0 && req.Cursor < floor {
		return nil, status.Errorf(codes.FailedPrecondition, "CURSOR_EXPIRED min_available_seq=%d", floor)
	}

	// mistakes + tags 共用同一序列，合并排序后截断
	mChanges, err := q.PullMistakeChanges(ctx, sqlcdb.PullMistakeChangesParams{
		UserID: uid, SyncSeq: req.Cursor, Limit: limit + 1,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "pull mistakes: %v", err)
	}
	tChanges, err := q.PullTagChanges(ctx, sqlcdb.PullTagChangesParams{
		UserID: pgtype.UUID{Bytes: uid, Valid: true}, SyncSeq: req.Cursor, Limit: limit + 1,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "pull tags: %v", err)
	}

	changes := make([]*mistakev1.Change, 0, len(mChanges)+len(tChanges))
	for _, row := range mChanges {
		ch, err := s.mistakeChange(ctx, q, row)
		if err != nil {
			return nil, status.Errorf(codes.Internal, "build change: %v", err)
		}
		changes = append(changes, ch)
	}
	for _, row := range tChanges {
		ch := &mistakev1.Change{
			SyncSeq: row.SyncSeq, EntityType: "tag", EntityId: row.ID.String(),
			UpdatedAt: timestamppb.New(row.UpdatedAt),
		}
		if row.DeletedAt.Valid {
			// 软删 tombstone → delete 事件（同 mistakes 范式：无 payload，仅标识）
			ch.Op = "delete"
		} else {
			ch.Op = "upsert"
			// sqlc 行直出：时间列为 time.Time（RFC3339 字符串），type 为字符串名
			payload, _ := json.Marshal(row)
			ch.Payload = payload
		}
		changes = append(changes, ch)
	}

	// 归并排序（两个序列各自有序）
	mergeSort(changes)

	resp := &mistakev1.SyncPullResponse{ServerTime: timestamppb.Now()}
	if len(changes) > int(limit) {
		changes = changes[:limit]
		resp.HasMore = true
	}
	resp.Changes = changes
	if n := len(changes); n > 0 {
		resp.NextCursor = changes[n-1].SyncSeq
	} else {
		resp.NextCursor = req.Cursor
	}
	if !resp.HasMore {
		// 排空后 cursor 推进到屏障下的序列 head（≤ head 的行均已提交且已返回），
		// 使空闲但已同步的客户端不被保留边界（sync_retention）前移误判为过期（SYNC_PROTOCOL.md §8.2）。
		head, err := syncguard.Head(ctx, tx, "mistake_sync_seq")
		if err != nil {
			return nil, status.Errorf(codes.Internal, "sync head: %v", err)
		}
		if head > resp.NextCursor {
			resp.NextCursor = head
		}
	}
	return resp, nil
}

// mistakeChange 构造下行变更；软删记录转为 delete 事件（§5.2 序列内删除）
func (s *MistakeServer) mistakeChange(ctx context.Context, q *sqlcdb.Queries, row sqlcdb.Mistake) (*mistakev1.Change, error) {
	ch := &mistakev1.Change{
		SyncSeq:    row.SyncSeq,
		EntityType: "mistake",
		EntityId:   row.ID.String(),
		UpdatedAt:  timestamppb.New(row.UpdatedAt),
	}
	if row.DeletedAt.Valid {
		ch.Op = "delete"
		return ch, nil
	}
	ch.Op = "upsert"
	kps, err := q.ListMistakeKps(ctx, row.ID)
	if err != nil {
		return nil, err
	}
	tags, err := q.ListMistakeTags(ctx, row.ID)
	if err != nil {
		return nil, err
	}
	pb := mistakeToProto(row, kps, tags)
	// 下行 payload 编码契约（§3.3）：protojson 输出 RFC3339 时间字符串与枚举名，snake_case 键
	payload, err := syncPayloadJSON.Marshal(pb)
	if err != nil {
		return nil, err
	}
	ch.Payload = payload
	return ch, nil
}

// ================= 查询类 RPC =================

func (s *MistakeServer) GetMistake(ctx context.Context, req *mistakev1.GetMistakeRequest) (*mistakev1.Mistake, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	id, err := uuid.Parse(req.Id)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid id")
	}
	q := sqlcdb.New(s.pool)
	row, err := q.GetMistake(ctx, sqlcdb.GetMistakeParams{ID: id, UserID: uid})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "mistake not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "get mistake: %v", err)
	}
	// 关联查询失败降级为空关联而非整请求报错：主实体已取到，
	// kp_ids/tag_ids 缺失仅影响展示标注（调用方按空列表处理），但须留日志可追查
	kps, err := q.ListMistakeKps(ctx, id)
	if err != nil {
		log.Printf("GetMistake %s: list kps failed (degraded): %v", id, err)
		kps = nil
	}
	tags, err := q.ListMistakeTags(ctx, id)
	if err != nil {
		log.Printf("GetMistake %s: list tags failed (degraded): %v", id, err)
		tags = nil
	}
	return mistakeToProto(row, kps, tags), nil
}

func (s *MistakeServer) ListMistakes(ctx context.Context, req *mistakev1.ListMistakesRequest) (*mistakev1.ListMistakesResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	limit := req.Page.GetLimit()
	if limit <= 0 || limit > 100 {
		limit = 20
	}

	// keyset 游标解码：base64("RFC3339Nano|uuid")；首页用 +infinity
	cursorTime := time.Date(9999, 12, 31, 0, 0, 0, 0, time.UTC)
	cursorID := uuid.Max
	if c := req.Page.GetCursor(); c != "" {
		t, id, err := decodeCursor(c)
		if err != nil {
			return nil, status.Error(codes.InvalidArgument, "invalid cursor")
		}
		cursorTime, cursorID = t, id
	}

	tagIDs, err := parseTagFilter(req.TagId, req.TagIds)
	if err != nil {
		return nil, err
	}
	q2, err := normalizeSearchQuery(req.Q)
	if err != nil {
		return nil, err
	}
	archived := req.Archived
	switch archived {
	case "":
		archived = "exclude"
	case "exclude", "only", "include":
	default:
		return nil, status.Error(codes.InvalidArgument, "VALIDATION_FAILED: archived 须为 exclude/only/include")
	}
	var createdFrom, createdTo pgtype.Timestamptz
	if req.CreatedFrom != nil {
		createdFrom = pgtype.Timestamptz{Time: req.CreatedFrom.AsTime(), Valid: true}
	}
	if req.CreatedTo != nil {
		createdTo = pgtype.Timestamptz{Time: req.CreatedTo.AsTime(), Valid: true}
	}
	mastery := ""
	if req.Mastery != commonv1.MasteryStatus_MASTERY_STATUS_UNSPECIFIED {
		mastery = req.Mastery.String()
	}

	rows, err := q.ListMistakesFiltered(ctx, sqlcdb.ListMistakesFilteredParams{
		OwnerID:     uid,
		SubjectID:   int16(req.SubjectId),
		KpID:        req.KpId,
		TagIds:      tagIDs,
		Mastery:     mastery,
		Q:           escapeILike(q2),
		CreatedFrom: createdFrom,
		CreatedTo:   createdTo,
		Archived:    archived,
		CursorTime:  cursorTime,
		CursorID:    cursorID,
		PageLimit:   limit + 1,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list mistakes: %v", err)
	}

	resp := &mistakev1.ListMistakesResponse{Page: &commonv1.PageResponse{}}
	if len(rows) > int(limit) {
		rows = rows[:limit]
		resp.Page.HasMore = true
		last := rows[len(rows)-1]
		resp.Page.NextCursor = encodeCursor(last.CreatedAt, last.ID)
	}
	// 批量回填 kp_ids/tag_ids（一次 IN 查询而非 N+1）：
	// 下行 Mistake 需带关联——export worker 的 kp_ids 本地过滤依赖该字段，
	// 缺失会让 kp 过滤恒为空结果
	kpMap, tagMap, err := loadAssociations(ctx, q, rows)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list associations: %v", err)
	}
	for _, row := range rows {
		resp.Items = append(resp.Items, mistakeToProto(row, kpMap[row.ID], tagMap[row.ID]))
	}
	return resp, nil
}

// escapeILike 转义 ILIKE 元字符（%/\_），配合查询侧 ESCAPE '\' 防通配符注入。
func escapeILike(s string) string {
	r := strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)
	return r.Replace(s)
}

// loadAssociations 批量取回一页错题的 kp/tag 关联（各一次 IN 查询）。
func loadAssociations(ctx context.Context, q *sqlcdb.Queries, rows []sqlcdb.Mistake) (map[uuid.UUID][]int64, map[uuid.UUID][]uuid.UUID, error) {
	kpMap := make(map[uuid.UUID][]int64, len(rows))
	tagMap := make(map[uuid.UUID][]uuid.UUID, len(rows))
	if len(rows) == 0 {
		return kpMap, tagMap, nil
	}
	ids := make([]uuid.UUID, len(rows))
	for i, row := range rows {
		ids[i] = row.ID
	}
	kpRows, err := q.ListMistakeKpsByIDs(ctx, ids)
	if err != nil {
		return nil, nil, err
	}
	for _, r := range kpRows {
		kpMap[r.MistakeID] = append(kpMap[r.MistakeID], r.KpID)
	}
	tagRows, err := q.ListMistakeTagsByIDs(ctx, ids)
	if err != nil {
		return nil, nil, err
	}
	for _, r := range tagRows {
		tagMap[r.MistakeID] = append(tagMap[r.MistakeID], r.TagID)
	}
	return kpMap, tagMap, nil
}

// keyset 游标编解码：created_at 精度到微秒 + id 防同时间戳并列
func encodeCursor(t time.Time, id uuid.UUID) string {
	return base64.RawURLEncoding.EncodeToString([]byte(t.Format(time.RFC3339Nano) + "|" + id.String()))
}

func decodeCursor(c string) (time.Time, uuid.UUID, error) {
	raw, err := base64.RawURLEncoding.DecodeString(c)
	if err != nil {
		return time.Time{}, uuid.Nil, err
	}
	parts := strings.SplitN(string(raw), "|", 2)
	if len(parts) != 2 {
		return time.Time{}, uuid.Nil, fmt.Errorf("bad cursor format")
	}
	t, err := time.Parse(time.RFC3339Nano, parts[0])
	if err != nil {
		return time.Time{}, uuid.Nil, err
	}
	id, err := uuid.Parse(parts[1])
	return t, id, err
}

func (s *MistakeServer) BatchGetMistakes(ctx context.Context, req *mistakev1.BatchGetMistakesRequest) (*mistakev1.BatchGetMistakesResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	resp := &mistakev1.BatchGetMistakesResponse{}
	for _, idStr := range req.Ids {
		id, err := uuid.Parse(idStr)
		if err != nil {
			continue
		}
		row, err := q.GetMistake(ctx, sqlcdb.GetMistakeParams{ID: id, UserID: uid})
		if err != nil {
			continue
		}
		resp.Items = append(resp.Items, mistakeToProto(row, nil, nil))
	}
	return resp, nil
}

func publishConfirmed(ctx context.Context, tx pgx.Tx, uid, id uuid.UUID) error {
	ev, err := eventbus.NewEvent(eventbus.TopicMistakeConfirmed, mistakeConfirmedPayload{
		MistakeID: id.String(), UserID: uid.String(),
	})
	if err != nil {
		return err
	}
	return outbox.NewPublisher().PublishTx(ctx, tx, eventbus.TopicMistakeConfirmed, uid.String(), ev)
}

func normalizedDuplicateStemText(stem string) string {
	return strings.ToLower(strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) {
			return -1
		}
		return r
	}, stem))
}

func normalizedDuplicateStem(content *commonv1.ProblemContent) string {
	if content == nil {
		return ""
	}
	return normalizedDuplicateStemText(content.GetStemText())
}

func generatedMistakeSource(source *string) bool {
	if source == nil {
		return false
	}
	switch strings.ToUpper(*source) {
	case "VARIANT", "PRACTICE", "GENERATED", "PRACTICE_VARIANT":
		return true
	default:
		return false
	}
}

func (s *MistakeServer) ConfirmOcr(ctx context.Context, req *mistakev1.ConfirmOcrRequest) (*mistakev1.Mistake, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	id, err := uuid.Parse(req.Id)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid id")
	}
	if !req.Accepted {
		// 放弃识别结果：整题软删（产品决策 2026-10：删除方式统一走 deleted_at，
		// 与 SyncPush delete 一致，同步下行以 delete 事件通知其他端）。
		// 不联动删除 review_plans：复习侧按计划存续，且软删不会触发 ON DELETE CASCADE。
		if _, err := sqlcdb.New(s.pool).SoftDeleteMistake(ctx, sqlcdb.SoftDeleteMistakeParams{
			ID: id, UserID: uid,
		}); errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Error(codes.NotFound, "mistake not found")
		} else if err != nil {
			return nil, status.Errorf(codes.Internal, "reject ocr: %v", err)
		}
		return &mistakev1.Mistake{Id: id.String()}, nil
	}
	content, err := json.Marshal(req.Content)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid content")
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)

	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1,35))`, uid.String()); err != nil {
		return nil, status.Errorf(codes.Internal, "lock duplicate confirmation: %v", err)
	}
	candidate, err := tq.GetMistakeForUpdate(ctx, sqlcdb.GetMistakeForUpdateParams{ID: id, UserID: uid})
	if errors.Is(err, pgx.ErrNoRows) || err == nil && candidate.DeletedAt.Valid {
		return nil, status.Error(codes.NotFound, "mistake not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "lock mistake: %v", err)
	}
	if stem := normalizedDuplicateStem(req.Content); stem != "" {
		duplicate, duplicateErr := tq.FindDuplicateMistake(ctx, sqlcdb.FindDuplicateMistakeParams{
			UserID: uid, SubjectID: candidate.SubjectID, ID: id, Stem: stem,
		})
		if duplicateErr == nil {
			kps, err := tq.ListMistakeKps(ctx, duplicate.ID)
			if err != nil {
				return nil, status.Errorf(codes.Internal, "load duplicate knowledge points: %v", err)
			}
			tags, err := tq.ListMistakeTags(ctx, duplicate.ID)
			if err != nil {
				return nil, status.Errorf(codes.Internal, "load duplicate tags: %v", err)
			}
			if _, err := tq.SoftDeleteMistake(ctx, sqlcdb.SoftDeleteMistakeParams{ID: id, UserID: uid}); err != nil {
				return nil, status.Errorf(codes.Internal, "discard duplicate capture: %v", err)
			}
			if err := tx.Commit(ctx); err != nil {
				return nil, status.Errorf(codes.Internal, "commit duplicate capture: %v", err)
			}
			return mistakeToProto(duplicate, kps, tags), nil
		}
		if !errors.Is(duplicateErr, pgx.ErrNoRows) {
			return nil, status.Errorf(codes.Internal, "find duplicate capture: %v", duplicateErr)
		}
	}

	row, err := tq.ConfirmMistakeOcr(ctx, sqlcdb.ConfirmMistakeOcrParams{
		ID: id, UserID: uid, Content: content,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "mistake not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "confirm ocr: %v", err)
	}
	if err := tq.ReplaceMistakeKps(ctx, sqlcdb.ReplaceMistakeKpsParams{MistakeID: id, Column2: req.KpIds}); err != nil {
		return nil, status.Errorf(codes.Internal, "confirm kps: %v", err)
	}
	// 确认后同事务 outbox 落 mistake.confirmed → review-svc 创建复习计划（§5.4）
	ev, err := eventbus.NewEvent(eventbus.TopicMistakeConfirmed, mistakeConfirmedPayload{MistakeID: id.String(), UserID: uid.String()})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "build event: %v", err)
	}
	if err := s.pub.PublishTx(ctx, tx, eventbus.TopicMistakeConfirmed, uid.String(), ev); err != nil {
		return nil, status.Errorf(codes.Internal, "publish event: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return mistakeToProto(row, req.KpIds, nil), nil
}

// ================= 内部 RPC（跨服务） =================

// ApplyOcrResult ocr-svc 回写识别结果：内容 + 状态推进 DONE + AI 推荐知识点（未确认）。
// 本 RPC 是 mistake.recognized 事件的补偿通道（§5.2）：事件未能到达时由 ocr-svc 直连调用。
// 因此落库后须同事务补发 mistake.recognized → notification-svc 推送「识别完成」；
// 本服务消费侧重复应用是幂等更新（ConfirmMistakeOcr + InsertSuggestedKps ON CONFLICT），不会重复生效。
func (s *MistakeServer) ApplyOcrResult(ctx context.Context, req *mistakev1.ApplyOcrResultRequest) (*mistakev1.Mistake, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	id, err := uuid.Parse(req.MistakeId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid mistake_id")
	}
	content, err := json.Marshal(req.Recognized)
	if err != nil || req.Recognized == nil {
		return nil, status.Error(codes.InvalidArgument, "invalid recognized content")
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)

	row, applied, err := applyOcrResult(ctx, sqlcdb.New(tx), uid, id, content, req.SuggestedKpIds)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "mistake not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "apply ocr: %v", err)
	}
	if !applied {
		return mistakeToProto(row, nil, nil), nil
	}
	// 同事务 outbox 落 mistake.recognized（§5.3 原子性）：回写成功 ⇒ 推送事件必达
	ev, err := eventbus.NewEvent(eventbus.TopicMistakeRecognized, recognizedPayload{
		MistakeID:      id.String(),
		UserID:         uid.String(),
		Recognized:     content,
		SuggestedKpIDs: req.SuggestedKpIds,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "build event: %v", err)
	}
	if req.ResultId != "" {
		if _, err := uuid.Parse(req.ResultId); err != nil {
			return nil, status.Error(codes.InvalidArgument, "invalid result_id")
		}
		ev.ID = req.ResultId
	}
	if err := s.pub.PublishTx(ctx, tx, eventbus.TopicMistakeRecognized, uid.String(), ev); err != nil {
		return nil, status.Errorf(codes.Internal, "publish event: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return mistakeToProto(row, req.SuggestedKpIds, nil), nil
}

// applyOcrResult 识别结果落库共用逻辑：ApplyOcrResult RPC 与 mistake.recognized
// 事件消费者（consumer.go）复用。q 可绑定 tx（消费方在幂等事务内调用）。
func applyOcrResult(ctx context.Context, q *sqlcdb.Queries, uid, id uuid.UUID, content json.RawMessage, suggestedKpIDs []int64) (sqlcdb.Mistake, bool, error) {
	row, err := q.ApplyRecognizedContent(ctx, sqlcdb.ApplyRecognizedContentParams{
		ID: id, UserID: uid, Column3: content,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		row, err = q.GetMistake(ctx, sqlcdb.GetMistakeParams{ID: id, UserID: uid})
		return row, false, err
	}
	if err != nil {
		return sqlcdb.Mistake{}, false, err
	}
	if len(suggestedKpIDs) > 0 {
		if err := q.InsertSuggestedKps(ctx, sqlcdb.InsertSuggestedKpsParams{
			MistakeID: id, Column2: suggestedKpIDs,
		}); err != nil {
			return sqlcdb.Mistake{}, false, err
		}
	}
	return row, true, nil
}

// CreateMistake 跨服务创建错题（幂等：调用方 UUID 冲突时返回既有记录）。
func (s *MistakeServer) CreateMistake(ctx context.Context, req *mistakev1.CreateMistakeRequest) (*mistakev1.Mistake, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	id, err := uuid.Parse(req.Id)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid id")
	}
	content, err := json.Marshal(req.Content)
	if err != nil || len(content) == 0 || string(content) == "null" {
		return nil, status.Error(codes.InvalidArgument, "content required")
	}
	provenance, err := createMistakeProvenance(req.Provenance)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid provenance")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin create: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	row, err := q.InsertMistakeIdempotent(ctx, sqlcdb.InsertMistakeIdempotentParams{
		ID: id, UserID: uid, SubjectID: int16(req.SubjectId), Content: content,
		Source:     textOrNull(strPtr(req.Source)),
		Difficulty: int2OrNull(int16Ptr(req.Difficulty)),
		Provenance: provenance,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		// 幂等命中
		existing, err := q.GetMistake(ctx, sqlcdb.GetMistakeParams{ID: id, UserID: uid})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "reload: %v", err)
		}
		return mistakeToProto(existing, nil, nil), nil
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "create mistake: %v", err)
	}
	if len(req.KpIds) > 0 {
		if err := q.ReplaceMistakeKps(ctx, sqlcdb.ReplaceMistakeKpsParams{MistakeID: id, Column2: req.KpIds}); err != nil {
			return nil, status.Errorf(codes.Internal, "attach kps: %v", err)
		}
	}
	tagIDs, err := attachCompetitionTags(ctx, q, id, req.CompetitionTagCodes)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "attach competition tags: %v", err)
	}
	row.Provenance = provenance
	if err := publishConfirmed(ctx, tx, uid, id); err != nil {
		return nil, status.Errorf(codes.Internal, "publish confirmed: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit create: %v", err)
	}
	return mistakeToProto(row, req.KpIds, tagIDs), nil
}

func strPtr(s string) *string {
	if s == "" {
		return nil
	}
	return &s
}

func int16Ptr(v int32) *int16 {
	if v == 0 {
		return nil
	}
	r := int16(v)
	return &r
}

// ================= 知识点统计（knowledge-svc 染色数据源） =================

func (s *MistakeServer) GetKpStats(ctx context.Context, req *mistakev1.GetKpStatsRequest) (*mistakev1.GetKpStatsResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	rows, err := sqlcdb.New(s.pool).GetKpStats(ctx, sqlcdb.GetKpStatsParams{
		UserID: uid, Column2: int16(req.SubjectId), Column3: req.KpIds,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "kp stats: %v", err)
	}
	resp := &mistakev1.GetKpStatsResponse{}
	for _, r := range rows {
		resp.Stats = append(resp.Stats, &mistakev1.KpStat{
			KpId:            r.KpID,
			MistakeCount:    r.MistakeCount,
			UnmasteredCount: r.UnmasteredCount,
			TotalLapses:     r.TotalLapses,
		})
	}
	return resp, nil
}

// ================= 辅助 =================

func errResult(m *mistakev1.Mutation, code, msg string) *mistakev1.MutationResult {
	return &mistakev1.MutationResult{MutationId: m.MutationId, Status: "error", Code: code, Message: msg}
}

// syncPayloadJSON 下行 payload / 冲突 server_version 编码契约（SYNC_PROTOCOL.md §3.3）：
// protojson 默认输出 RFC3339 时间字符串与枚举名；UseProtoNames 保持 snake_case 键。
var syncPayloadJSON = protojson.MarshalOptions{UseProtoNames: true}

func ternaryTime(zero bool, t time.Time) time.Time {
	if zero {
		return time.Time{}
	}
	return t
}

func insertMistakeParams(id, uid uuid.UUID, p mistakePayload) sqlcdb.InsertMistakeParams {
	_, provenance, _ := provenanceUpdate(p.Provenance)
	return sqlcdb.InsertMistakeParams{
		ID: id, UserID: uid, SubjectID: p.SubjectID, Content: p.Content,
		Source:       textOrNull(p.Source),
		Difficulty:   int2OrNull(p.Difficulty),
		OcrConfirmed: firstImage(p.Content) == "",
		Provenance:   provenance,
	}
}

func updateMistakeParams(id, uid uuid.UUID, p mistakePayload) sqlcdb.UpdateMistakeByPushParams {
	set, provenance, _ := provenanceUpdate(p.Provenance)
	return sqlcdb.UpdateMistakeByPushParams{
		ID: id, UserID: uid, SubjectID: p.SubjectID, Content: p.Content,
		Source:        textOrNull(p.Source),
		Difficulty:    int2OrNull(p.Difficulty),
		ProvenanceSet: set,
		Provenance:    provenance,
	}
}

func pgUUID(id uuid.UUID) pgtype.UUID {
	return pgtype.UUID{Bytes: id, Valid: true}
}

func textOrNull(s *string) pgtype.Text {
	if s == nil {
		return pgtype.Text{}
	}
	return pgtype.Text{String: *s, Valid: true}
}

func int2OrNull(v *int16) pgtype.Int2 {
	if v == nil {
		return pgtype.Int2{}
	}
	return pgtype.Int2{Int16: *v, Valid: true}
}

var masteryToProto = map[sqlcdb.MasteryStatus]commonv1.MasteryStatus{
	sqlcdb.MasteryStatusUNMASTERED: commonv1.MasteryStatus_UNMASTERED,
	sqlcdb.MasteryStatusREVIEWING:  commonv1.MasteryStatus_REVIEWING,
	sqlcdb.MasteryStatusMASTERED:   commonv1.MasteryStatus_MASTERED,
}

func mistakeToProto(row sqlcdb.Mistake, kps []int64, tags []uuid.UUID) *mistakev1.Mistake {
	m := &mistakev1.Mistake{
		Id:        row.ID.String(),
		UserId:    row.UserID.String(),
		SubjectId: int32(row.SubjectID),
		OcrStatus: string(row.OcrStatus),
		Mastery:   masteryToProto[row.Mastery],
		CreatedAt: timestamppb.New(row.CreatedAt),
		UpdatedAt: timestamppb.New(row.UpdatedAt),
		SyncSeq:   row.SyncSeq,
	}
	if row.Source.Valid {
		m.Source = row.Source.String
	}
	if row.ArchivedAt.Valid {
		m.ArchivedAt = timestamppb.New(row.ArchivedAt.Time)
	}
	if row.Difficulty.Valid {
		m.Difficulty = int32(row.Difficulty.Int16)
	}
	if len(row.Content) > 0 {
		var content commonv1.ProblemContent
		if json.Unmarshal(row.Content, &content) == nil {
			m.Content = &content
		}
	}
	for _, kp := range kps {
		m.KpIds = append(m.KpIds, kp)
	}
	for _, t := range tags {
		m.TagIds = append(m.TagIds, t.String())
	}
	if len(row.Provenance) > 0 {
		st := &structpb.Struct{}
		if protojson.Unmarshal(row.Provenance, st) == nil {
			m.Provenance = st
		}
	}
	return m
}

func mergeSort(changes []*mistakev1.Change) {
	// 归并自两个各自有序的序列；数据量小直接用插入排序保持简单
	for i := 1; i < len(changes); i++ {
		for j := i; j > 0 && changes[j].SyncSeq < changes[j-1].SyncSeq; j-- {
			changes[j], changes[j-1] = changes[j-1], changes[j]
		}
	}
}
