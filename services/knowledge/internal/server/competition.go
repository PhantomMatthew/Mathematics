// 竞赛轨道与竞赛标签词表（000049）。面向用户的接口先过 competition.AccessAllowed
// （COMPETITION_ENABLED_STAGES 部署开关 + 用户年级）；MirrorCompetitionTags /
// GetContentSnapshot 仅限内部调用，且只接受指定调用方服务。
package server

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/competition"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/content"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/repo/sqlcdb"
)

const (
	defaultTagPageSize    = 50
	maxTagPageSize        = 200
	defaultMirrorPageSize = 200
	maxMirrorPageSize     = 500
	maxSnapshotProblems   = 60

	mirrorCallerService   = "mistake-svc"
	snapshotCallerService = "practice-svc"
)

func (s *KnowledgeServer) ListCompetitionTracks(ctx context.Context, req *knowledgev1.ListCompetitionTracksRequest) (*knowledgev1.ListCompetitionTracksResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if req.SubjectId < 0 || req.SubjectId > 32767 {
		return nil, status.Error(codes.InvalidArgument, "invalid subject_id")
	}
	q := sqlcdb.New(s.pool)
	allowed, reason, _, err := competitionAccess(ctx, q, uid)
	if err != nil {
		return nil, err
	}
	resp := &knowledgev1.ListCompetitionTracksResponse{
		Access: &knowledgev1.CompetitionAccess{Allowed: allowed, Reason: reason},
	}
	if !allowed {
		return resp, nil
	}
	tracks, err := q.ListCompetitionTracksBySubject(ctx, int16(req.SubjectId))
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list competition tracks: %v", err)
	}
	joined, err := joinedTracks(ctx, q, uid)
	if err != nil {
		return nil, err
	}
	for _, t := range tracks {
		resp.Tracks = append(resp.Tracks, trackToProto(t, joined[t.ID]))
	}
	return resp, nil
}

func (s *KnowledgeServer) SetCompetitionEnrollment(ctx context.Context, req *knowledgev1.SetCompetitionEnrollmentRequest) (*knowledgev1.SetCompetitionEnrollmentResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	if _, err := requireCompetitionAccess(ctx, q, uid); err != nil {
		return nil, err
	}
	track, err := findTrack(ctx, q, req.TrackId)
	if err != nil {
		return nil, err
	}
	if req.Joined {
		if track.Deprecated {
			return nil, status.Error(codes.FailedPrecondition, "COMPETITION_TRACK_DEPRECATED")
		}
		err = q.UpsertUserCompetitionTrack(ctx, sqlcdb.UpsertUserCompetitionTrackParams{UserID: uid, TrackID: track.ID})
	} else {
		err = q.DeleteUserCompetitionTrack(ctx, sqlcdb.DeleteUserCompetitionTrackParams{UserID: uid, TrackID: track.ID})
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "set competition enrollment: %v", err)
	}
	return &knowledgev1.SetCompetitionEnrollmentResponse{Track: trackToProto(track, req.Joined)}, nil
}

func (s *KnowledgeServer) GetCompetitionTree(ctx context.Context, req *knowledgev1.GetCompetitionTreeRequest) (*knowledgev1.GetCompetitionTreeResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	if _, err := requireCompetitionAccess(ctx, q, uid); err != nil {
		return nil, err
	}
	track, err := findTrack(ctx, q, req.TrackId)
	if err != nil {
		return nil, err
	}
	if track.Deprecated {
		return nil, status.Error(codes.NotFound, "COMPETITION_TRACK_NOT_FOUND")
	}
	joined, err := joinedTracks(ctx, q, uid)
	if err != nil {
		return nil, err
	}
	trackID := pgtype.Int2{Int16: track.ID, Valid: true}
	nodes, err := q.ListCompetitionNodesByTrack(ctx, trackID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list competition nodes: %v", err)
	}
	edges, err := q.ListCompetitionEdgesByTrack(ctx, trackID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list competition edges: %v", err)
	}
	resp := &knowledgev1.GetCompetitionTreeResponse{Track: trackToProto(track, joined[track.ID])}
	for _, p := range nodes {
		resp.Nodes = append(resp.Nodes, competitionNodeToProto(p))
	}
	for _, e := range edges {
		resp.Edges = append(resp.Edges, &knowledgev1.CompetitionEdge{
			Id: e.ID, FromKp: e.FromKp, ToKp: e.ToKp, Type: string(e.Type), Weight: e.Weight,
			FromName: e.FromName, ToName: e.ToName, CrossesCurriculum: e.CrossesCurriculum,
		})
	}
	return resp, nil
}

func (s *KnowledgeServer) ListCompetitionTags(ctx context.Context, req *knowledgev1.ListCompetitionTagsRequest) (*knowledgev1.ListCompetitionTagsResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if req.SubjectId < 0 || req.SubjectId > 32767 {
		return nil, status.Error(codes.InvalidArgument, "invalid subject_id")
	}
	if req.Facet != "" && !competition.ValidFacet(req.Facet) {
		return nil, status.Error(codes.InvalidArgument, "facet must be contest or topic")
	}
	if req.Limit < 0 {
		return nil, status.Error(codes.InvalidArgument, "invalid limit")
	}
	limit := int32(defaultTagPageSize)
	if req.Limit > 0 {
		limit = min(req.Limit, maxTagPageSize)
	}
	afterSort, afterID := int16(-32768), int32(0)
	if req.Cursor != "" {
		if afterSort, afterID, err = decodeTagCursor(req.Cursor); err != nil {
			return nil, status.Error(codes.InvalidArgument, "invalid cursor")
		}
	}
	q := sqlcdb.New(s.pool)
	enabled, err := requireCompetitionAccess(ctx, q, uid)
	if err != nil {
		return nil, err
	}
	stages := make([]string, 0, len(enabled))
	for stage := range enabled {
		stages = append(stages, stage)
	}
	sort.Strings(stages)
	rows, err := q.ListCompetitionTagsPage(ctx, sqlcdb.ListCompetitionTagsPageParams{
		SubjectID: int16(req.SubjectId), Facet: req.Facet, Stages: stages,
		AfterSortOrder: afterSort, AfterID: afterID, Lim: limit + 1,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list competition tags: %v", err)
	}
	resp := &knowledgev1.ListCompetitionTagsResponse{}
	if len(rows) > int(limit) {
		rows = rows[:limit]
		last := rows[len(rows)-1]
		resp.NextCursor = encodeTagCursor(last.SortOrder, last.ID)
	}
	for _, t := range rows {
		resp.Tags = append(resp.Tags, tagToProto(t))
	}
	return resp, nil
}

func (s *KnowledgeServer) MirrorCompetitionTags(ctx context.Context, req *knowledgev1.MirrorCompetitionTagsRequest) (*knowledgev1.MirrorCompetitionTagsResponse, error) {
	if err := requireCallerService(ctx, mirrorCallerService); err != nil {
		return nil, err
	}
	if req.Limit < 0 || req.AfterId < 0 {
		return nil, status.Error(codes.InvalidArgument, "invalid limit or after_id")
	}
	limit := int32(defaultMirrorPageSize)
	if req.Limit > 0 {
		limit = min(req.Limit, maxMirrorPageSize)
	}
	var after time.Time
	if req.AfterUpdatedAt != nil {
		if err := req.AfterUpdatedAt.CheckValid(); err != nil {
			return nil, status.Error(codes.InvalidArgument, "invalid after_updated_at")
		}
		after = req.AfterUpdatedAt.AsTime()
	}
	rows, err := sqlcdb.New(s.pool).ListCompetitionTagsUpdatedAfter(ctx, sqlcdb.ListCompetitionTagsUpdatedAfterParams{
		AfterUpdatedAt: after, AfterID: req.AfterId, Lim: limit + 1,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "mirror competition tags: %v", err)
	}
	resp := &knowledgev1.MirrorCompetitionTagsResponse{}
	if len(rows) > int(limit) {
		rows = rows[:limit]
		resp.HasMore = true
	}
	for _, t := range rows {
		resp.Tags = append(resp.Tags, tagToProto(t))
	}
	return resp, nil
}

// GetContentSnapshot 校验调用方与请求形状；快照本体由内容平台（content.Snapshot）提供，
// 该能力上线前返回 Unimplemented。
func (s *KnowledgeServer) GetContentSnapshot(ctx context.Context, req *knowledgev1.GetContentSnapshotRequest) (*knowledgev1.GetContentSnapshotResponse, error) {
	if err := requireCallerService(ctx, snapshotCallerService); err != nil {
		return nil, err
	}
	actingUser, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if actingUser == uuid.Nil {
		return nil, status.Error(codes.Unauthenticated, "acting user required")
	}
	if err := validateSnapshotRequest(req); err != nil {
		return nil, err
	}
	if s.pool == nil {
		return nil, status.Error(codes.Unavailable, "content storage unavailable")
	}
	refs := make([]content.SnapshotProblemRef, 0, len(req.Problems))
	for _, problem := range req.Problems {
		refs = append(refs, content.SnapshotProblemRef{ContentID: problem.GetContentId(), Revision: int(problem.GetRevision())})
	}
	result, err := content.Snapshot(ctx, s.pool, actingUser, content.SnapshotRequest{
		PaperID: req.PaperId, PaperRevision: int(req.PaperRevision), Problems: refs, MetadataOnly: req.MetadataOnly,
	})
	if err != nil {
		return nil, err
	}
	resp := &knowledgev1.GetContentSnapshotResponse{SubjectId: result.SubjectID}
	if result.Paper != nil {
		paper := &knowledgev1.ContentPaperSnapshot{Title: result.Paper.Title, DurationMinutes: int32(result.Paper.DurationMinutes), TotalScore: result.Paper.TotalScore}
		for _, section := range result.Paper.Sections {
			out := &knowledgev1.ContentPaperSection{Title: section.Title}
			for _, item := range section.Items {
				out.Items = append(out.Items, &knowledgev1.ContentItemRef{ContentId: item.ContentID, Revision: int32(item.Revision)})
			}
			paper.Sections = append(paper.Sections, out)
		}
		resp.Paper = paper
	}
	for _, problem := range result.Problems {
		resp.Problems = append(resp.Problems, &knowledgev1.ContentProblemSnapshot{
			ContentId: problem.ContentID, Revision: int32(problem.Revision), Body: problem.Body,
			TagCodes: problem.TagCodes, KpIds: problem.KpIDs, TrackIds: problem.TrackIDs,
		})
	}
	return resp, nil
}

func validateSnapshotRequest(req *knowledgev1.GetContentSnapshotRequest) error {
	hasPaper := req.PaperId != ""
	if hasPaper == (len(req.Problems) > 0) {
		return status.Error(codes.InvalidArgument, "exactly one of paper_id or problems is required")
	}
	if hasPaper {
		if _, err := uuid.Parse(req.PaperId); err != nil || req.PaperRevision <= 0 {
			return status.Error(codes.InvalidArgument, "paper_id must be a UUID with a positive paper_revision")
		}
		return nil
	}
	if req.PaperRevision != 0 {
		return status.Error(codes.InvalidArgument, "paper_revision requires paper_id")
	}
	if len(req.Problems) > maxSnapshotProblems {
		return status.Errorf(codes.InvalidArgument, "at most %d problems per snapshot", maxSnapshotProblems)
	}
	seen := make(map[string]bool, len(req.Problems))
	for _, p := range req.Problems {
		id, err := uuid.Parse(p.GetContentId())
		if err != nil || p.GetRevision() <= 0 {
			return status.Error(codes.InvalidArgument, "problems need a UUID content_id and a positive revision")
		}
		if seen[id.String()] {
			return status.Error(codes.InvalidArgument, "duplicate problem content_id")
		}
		seen[id.String()] = true
	}
	return nil
}

// requireCallerService 只接受指定服务签发的内部令牌（RequireInternalMethods 之后的第二道闸）。
func requireCallerService(ctx context.Context, service string) error {
	claims, ok := auth.ClaimsFromContext(ctx)
	if !ok || claims.Type != auth.TokenInternal || claims.Service != service {
		return status.Error(codes.PermissionDenied, "internal caller "+service+" required")
	}
	return nil
}

// competitionAccess 返回准入判定与开放学段；无 users 行视为未填年级。
func competitionAccess(ctx context.Context, q *sqlcdb.Queries, uid uuid.UUID) (bool, string, map[string]bool, error) {
	enabled := competition.EnabledStages()
	if len(enabled) == 0 {
		allowed, reason := competition.AccessAllowed(enabled, nil)
		return allowed, reason, enabled, nil
	}
	var grade *int16
	g, err := q.GetUserGrade(ctx, uid)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return false, "", nil, status.Errorf(codes.Internal, "user grade: %v", err)
	}
	if err == nil && g.Valid {
		grade = &g.Int16
	}
	allowed, reason := competition.AccessAllowed(enabled, grade)
	return allowed, reason, enabled, nil
}

func requireCompetitionAccess(ctx context.Context, q *sqlcdb.Queries, uid uuid.UUID) (map[string]bool, error) {
	allowed, reason, enabled, err := competitionAccess(ctx, q, uid)
	if err != nil {
		return nil, err
	}
	if !allowed {
		return nil, status.Error(codes.PermissionDenied, reason)
	}
	return enabled, nil
}

// findTrack 轨道数量很少，全表读出后按 id 过滤（含已弃用，调用方决定是否可见）。
func findTrack(ctx context.Context, q *sqlcdb.Queries, id int32) (sqlcdb.CompetitionTrack, error) {
	if id < 1 || id > 32767 {
		return sqlcdb.CompetitionTrack{}, status.Error(codes.InvalidArgument, "invalid track_id")
	}
	tracks, err := q.CatalogSnapshotTracks(ctx)
	if err != nil {
		return sqlcdb.CompetitionTrack{}, status.Errorf(codes.Internal, "load competition tracks: %v", err)
	}
	for _, t := range tracks {
		if int32(t.ID) == id {
			return t, nil
		}
	}
	return sqlcdb.CompetitionTrack{}, status.Error(codes.NotFound, "COMPETITION_TRACK_NOT_FOUND")
}

func joinedTracks(ctx context.Context, q *sqlcdb.Queries, uid uuid.UUID) (map[int16]bool, error) {
	ids, err := q.ListUserCompetitionTrackIDs(ctx, uid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list joined tracks: %v", err)
	}
	joined := make(map[int16]bool, len(ids))
	for _, id := range ids {
		joined[id] = true
	}
	return joined, nil
}

func trackToProto(t sqlcdb.CompetitionTrack, joined bool) *knowledgev1.CompetitionTrack {
	meta := competition.DecodeTrackMetadata(t.Metadata)
	out := &knowledgev1.CompetitionTrack{
		Id: int32(t.ID), SubjectId: int32(t.SubjectID), Code: t.Code, Name: t.Name,
		SortOrder: int32(t.SortOrder), Version: meta.Version, ReviewStatus: meta.ReviewStatus, Joined: joined,
	}
	var levels []competition.Level
	if json.Unmarshal(t.Levels, &levels) == nil {
		for _, l := range levels {
			out.Levels = append(out.Levels, &knowledgev1.CompetitionLevel{
				Code: l.Code, Name: l.Name, SortOrder: int32(l.SortOrder), Stages: l.Stages,
			})
		}
	}
	return out
}

func competitionNodeToProto(p sqlcdb.KnowledgePoint) *knowledgev1.CompetitionNode {
	node := &knowledgev1.CompetitionNode{
		Id: p.ID, Code: p.Code.String, SubjectId: int32(p.SubjectID), TrackId: int32(p.TrackID.Int16),
		Name: p.Name, Level: int32(p.Level), SortOrder: p.SortOrder,
		CompetitionLevel: p.CompetitionLevel.String, Summary: p.Summary.String,
	}
	if p.ParentID.Valid {
		node.ParentId = &p.ParentID.Int64
	}
	return node
}

func tagToProto(t sqlcdb.CompetitionTag) *knowledgev1.CompetitionTag {
	years := make([]int32, 0, len(t.WhitelistYears))
	for _, y := range t.WhitelistYears {
		years = append(years, int32(y))
	}
	return &knowledgev1.CompetitionTag{
		Id: t.ID, Code: t.Code, Facet: t.Facet, SubjectId: int32(t.SubjectID), TrackId: int32(t.TrackID.Int16),
		Name: t.Name, Organizer: t.Organizer, Stages: t.Stages, WhitelistYears: years,
		Visibility: t.Visibility, Origin: t.Origin, SortOrder: int32(t.SortOrder), Deprecated: t.Deprecated,
		UpdatedAt: timestamppb.New(t.UpdatedAt),
	}
}

// tagCursor 标签列表游标：base64url("<sort_order>|<id>")，与 (sort_order, id) 全序对应。
func encodeTagCursor(sortOrder int16, id int32) string {
	return base64.RawURLEncoding.EncodeToString([]byte(fmt.Sprintf("%d|%d", sortOrder, id)))
}

func decodeTagCursor(raw string) (int16, int32, error) {
	b, err := base64.RawURLEncoding.DecodeString(raw)
	if err != nil {
		return 0, 0, err
	}
	sortPart, idPart, ok := strings.Cut(string(b), "|")
	if !ok {
		return 0, 0, errors.New("bad cursor format")
	}
	sortOrder, err := strconv.ParseInt(sortPart, 10, 16)
	if err != nil {
		return 0, 0, err
	}
	id, err := strconv.ParseInt(idPart, 10, 32)
	if err != nil || id < 0 {
		return 0, 0, errors.New("bad cursor id")
	}
	return int16(sortOrder), int32(id), nil
}
