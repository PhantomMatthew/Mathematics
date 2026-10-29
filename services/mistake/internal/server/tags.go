package server

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/repo/sqlcdb"
)

const (
	maxTagsPerUser    = 50
	maxTagNameRunes   = 20
	maxTagsPerMistake = 10
)

// ruleError 业务规则错误：同一个 code 既作为 sync 逐条结果的 code，也作为 gRPC 消息前缀
// （网关 splitPrefix 解析为 REST 错误码）。
type ruleError struct {
	Code string
	Msg  string
	GRPC codes.Code
}

func (e *ruleError) Error() string { return e.Code + ": " + e.Msg }

func (e *ruleError) status() error { return status.Error(e.GRPC, e.Error()) }

// toStatus 把 ruleError 转 gRPC 状态，其它错误按 Internal 收口。
func toStatus(err error, what string) error {
	var re *ruleError
	if errors.As(err, &re) {
		return re.status()
	}
	if _, ok := status.FromError(err); ok && status.Code(err) != codes.Unknown {
		return err
	}
	return status.Errorf(codes.Internal, "%s: %v", what, err)
}

var (
	errTagNameInvalid = func(msg string) *ruleError {
		return &ruleError{"TAG_NAME_INVALID", msg, codes.InvalidArgument}
	}
	errTagDuplicate = &ruleError{"TAG_NAME_DUPLICATE", "标签名已存在（不区分大小写）", codes.AlreadyExists}
	errTagLimit     = &ruleError{"TAG_LIMIT_EXCEEDED", fmt.Sprintf("每个用户最多 %d 个标签", maxTagsPerUser), codes.FailedPrecondition}
	errTagNotFound  = &ruleError{"TAG_NOT_FOUND", "标签不存在", codes.NotFound}
	errTagReadonly  = &ruleError{"TAG_READONLY", "系统预置标签只读", codes.PermissionDenied}
	errTooManyTags  = &ruleError{"TAG_LIMIT_PER_MISTAKE", fmt.Sprintf("每条错题最多 %d 个标签", maxTagsPerMistake), codes.FailedPrecondition}
)

// normalizeTagName 去首尾空白后校验：1..20 个字符（按 rune 计）、合法 UTF-8、
// 不含控制/格式字符（含 \n \t、零宽字符、双向控制符）。
func normalizeTagName(raw string) (string, *ruleError) {
	name := strings.TrimSpace(raw)
	if !utf8.ValidString(name) {
		return "", errTagNameInvalid("标签名不是合法 UTF-8")
	}
	n := utf8.RuneCountInString(name)
	if n < 1 || n > maxTagNameRunes {
		return "", errTagNameInvalid(fmt.Sprintf("标签名长度需为 1..%d 个字符", maxTagNameRunes))
	}
	for _, r := range name {
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) || r == '\u2028' || r == '\u2029' {
			return "", errTagNameInvalid("标签名不得包含控制字符")
		}
	}
	return name, nil
}

// checkTagWrite 标签写入前的名称/上限/重名校验。调用方须已在事务内并先取得 LockUserTags，
// 使「计数/查重 → 写入」对同一用户串行。alive=false 表示将新建或复活（占用名额）。
func checkTagWrite(ctx context.Context, q *sqlcdb.Queries, uid, id uuid.UUID, rawName string, alive bool) (string, error) {
	name, rerr := normalizeTagName(rawName)
	if rerr != nil {
		return "", rerr
	}
	if !alive {
		n, err := q.CountLiveUserTags(ctx, pgUUID(uid))
		if err != nil {
			return "", fmt.Errorf("count tags: %w", err)
		}
		if n >= maxTagsPerUser {
			return "", errTagLimit
		}
	}
	_, err := q.FindLiveTagByName(ctx, sqlcdb.FindLiveTagByNameParams{UserID: pgUUID(uid), Lower: name, ID: id})
	if err == nil {
		return "", errTagDuplicate
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return "", fmt.Errorf("find tag by name: %w", err)
	}
	return name, nil
}

// softDeleteTagAndDetach 软删标签并摘除其在该用户错题上的全部关联，
// 同时刷新受影响错题版本（sync_seq），使其他设备经下行得到新的 tag_ids。
func softDeleteTagAndDetach(ctx context.Context, q *sqlcdb.Queries, uid, id uuid.UUID) (seq int64, detached int, err error) {
	row, err := q.SoftDeleteTag(ctx, sqlcdb.SoftDeleteTagParams{ID: id, UserID: pgUUID(uid)})
	if err != nil {
		return 0, 0, err
	}
	ids, err := q.DetachTagFromMistakes(ctx, sqlcdb.DetachTagFromMistakesParams{TagID: id, UserID: uid})
	if err != nil {
		return 0, 0, err
	}
	if len(ids) > 0 {
		if _, err := q.TouchMistakesByIDs(ctx, sqlcdb.TouchMistakesByIDsParams{Column1: ids, UserID: uid}); err != nil {
			return 0, 0, err
		}
	}
	return row.SyncSeq, len(ids), nil
}

func tagToProto(t sqlcdb.Tag, count int32) *mistakev1.Tag {
	return &mistakev1.Tag{
		Id: t.ID.String(), Name: t.Name, Type: t.Type, SortOrder: t.SortOrder,
		System: !t.UserID.Valid, MistakeCount: count,
		CreatedAt: timestamppb.New(t.CreatedAt), UpdatedAt: timestamppb.New(t.UpdatedAt),
		SyncSeq: t.SyncSeq,
	}
}

func (s *MistakeServer) ListTags(ctx context.Context, _ *mistakev1.ListTagsRequest) (*mistakev1.ListTagsResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	rows, err := sqlcdb.New(s.pool).ListTagsWithCount(ctx, uid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list tags: %v", err)
	}
	resp := &mistakev1.ListTagsResponse{Items: make([]*mistakev1.Tag, 0, len(rows))}
	for _, r := range rows {
		resp.Items = append(resp.Items, tagToProto(sqlcdb.Tag{
			ID: r.ID, UserID: r.UserID, Name: r.Name, Type: r.Type, SortOrder: r.SortOrder,
			CreatedAt: r.CreatedAt, UpdatedAt: r.UpdatedAt, SyncSeq: r.SyncSeq,
		}, r.MistakeCount))
	}
	return resp, nil
}

func (s *MistakeServer) CreateTag(ctx context.Context, req *mistakev1.CreateTagRequest) (*mistakev1.Tag, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	id := uuid.New()
	if req.Id != "" {
		if id, err = uuid.Parse(req.Id); err != nil {
			return nil, status.Error(codes.InvalidArgument, "VALIDATION_FAILED: invalid id")
		}
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	if err := q.LockUserTags(ctx, uid.String()); err != nil {
		return nil, status.Errorf(codes.Internal, "lock tags: %v", err)
	}

	// 调用方给定 id 视作幂等键：已存在且同名 → 原样返回；否则 id 被占用
	if req.Id != "" {
		existing, err := q.GetTagForUpdate(ctx, sqlcdb.GetTagForUpdateParams{ID: id, UserID: pgUUID(uid)})
		if err == nil {
			if existing.DeletedAt.Valid || !strings.EqualFold(existing.Name, strings.TrimSpace(req.Name)) {
				return nil, (&ruleError{"TAG_ID_TAKEN", "标签 id 已被占用", codes.AlreadyExists}).status()
			}
			return tagToProto(existing, 0), nil
		} else if !errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Errorf(codes.Internal, "load tag: %v", err)
		}
	}
	name, err := checkTagWrite(ctx, q, uid, id, req.Name, false)
	if err != nil {
		return nil, toStatus(err, "create tag")
	}
	row, err := q.InsertTag(ctx, sqlcdb.InsertTagParams{
		ID: id, UserID: pgUUID(uid), Name: name, Type: "CUSTOM", SortOrder: req.SortOrder,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "insert tag: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return tagToProto(row, 0), nil
}

// loadOwnTag 取自有标签并加行锁；系统预置标签 → TAG_READONLY；不存在 → TAG_NOT_FOUND。
func loadOwnTag(ctx context.Context, q *sqlcdb.Queries, uid, id uuid.UUID) (sqlcdb.Tag, error) {
	row, err := q.GetTagForUpdate(ctx, sqlcdb.GetTagForUpdateParams{ID: id, UserID: pgUUID(uid)})
	if err == nil {
		return row, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return sqlcdb.Tag{}, fmt.Errorf("load tag: %w", err)
	}
	if sys, serr := q.IsSystemTag(ctx, id); serr == nil && sys {
		return sqlcdb.Tag{}, errTagReadonly
	}
	return sqlcdb.Tag{}, errTagNotFound
}

func (s *MistakeServer) UpdateTag(ctx context.Context, req *mistakev1.UpdateTagRequest) (*mistakev1.Tag, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	id, err := uuid.Parse(req.Id)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "VALIDATION_FAILED: invalid id")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	if err := q.LockUserTags(ctx, uid.String()); err != nil {
		return nil, status.Errorf(codes.Internal, "lock tags: %v", err)
	}
	existing, err := loadOwnTag(ctx, q, uid, id)
	if err != nil {
		return nil, toStatus(err, "update tag")
	}
	if existing.DeletedAt.Valid {
		return nil, errTagNotFound.status()
	}
	name := existing.Name
	if req.Name != nil && strings.TrimSpace(*req.Name) != existing.Name {
		if name, err = checkTagWrite(ctx, q, uid, id, *req.Name, true); err != nil {
			return nil, toStatus(err, "update tag")
		}
	}
	sortOrder := existing.SortOrder
	if req.SortOrder != nil {
		sortOrder = *req.SortOrder
	}
	row, err := q.UpdateTagByPush(ctx, sqlcdb.UpdateTagByPushParams{ID: id, UserID: pgUUID(uid), Name: name, SortOrder: sortOrder})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "update tag: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return tagToProto(row, 0), nil
}

func (s *MistakeServer) DeleteTag(ctx context.Context, req *mistakev1.DeleteTagRequest) (*mistakev1.DeleteTagResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	id, err := uuid.Parse(req.Id)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "VALIDATION_FAILED: invalid id")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)
	existing, err := loadOwnTag(ctx, q, uid, id)
	if err != nil {
		return nil, toStatus(err, "delete tag")
	}
	if existing.DeletedAt.Valid { // 幂等：已删视为成功
		return &mistakev1.DeleteTagResponse{}, nil
	}
	_, n, err := softDeleteTagAndDetach(ctx, q, uid, id)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "delete tag: %v", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return &mistakev1.DeleteTagResponse{DetachedMistakes: int32(n)}, nil
}
