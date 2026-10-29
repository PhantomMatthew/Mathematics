// 多教材版本（ARCHITECTURE.md §10.6）：版本列表、用户选择、跨版本映射，
// 以及「优先用户所选版本、无选择时回退全部版本」的解析逻辑。
package server

import (
	"context"
	"errors"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	course "github.com/phantommatthew/mathematics/pkg/curriculum"
	"github.com/phantommatthew/mathematics/pkg/education"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/repo/sqlcdb"
)

func curriculumToProto(c sqlcdb.Curricula) *knowledgev1.Curriculum {
	m := course.Decode(c.Metadata, c.Stage)
	return &knowledgev1.Curriculum{
		Id: int32(c.ID), SubjectId: int32(c.SubjectID), Code: c.Code, Name: c.Name,
		Publisher: c.Publisher, Stage: c.Stage, SortOrder: int32(c.SortOrder), Deprecated: c.Deprecated,
		Metadata: &knowledgev1.CurriculumMetadata{
			Version: m.Version, GradeMin: int32(m.GradeMin), GradeMax: int32(m.GradeMax),
			CourseScope: m.CourseScope, ReviewStatus: m.ReviewStatus, BasedOn: m.BasedOn,
			ReviewedBy: m.ReviewedBy, ReviewedAt: m.ReviewedAt,
		},
	}
}

// selectedCurriculum 返回用户为学科选定的版本 id；无选择 / 版本已废弃 / 查询失败均返回 0
// （调用方回退全部版本，选择偏好是增强信息，绝不因此报错）。
func (s *KnowledgeServer) selectedCurriculum(ctx context.Context, uid uuid.UUID, subjectID int16) int16 {
	c, err := sqlcdb.New(s.pool).GetUserCurriculum(ctx, sqlcdb.GetUserCurriculumParams{UserID: uid, SubjectID: subjectID})
	if err != nil {
		return 0
	}
	return c.ID
}

func (s *KnowledgeServer) ListCurricula(ctx context.Context, req *knowledgev1.ListCurriculaRequest) (*knowledgev1.ListCurriculaResponse, error) {
	if _, err := userID(ctx); err != nil {
		return nil, err
	}
	if req.SubjectId < 0 || req.SubjectId > 32767 {
		return nil, status.Error(codes.InvalidArgument, "invalid subject_id")
	}
	if req.Stage != "" && !education.ValidStage(req.Stage) {
		return nil, status.Error(codes.InvalidArgument, "stage must be primary, junior or senior")
	}
	q := sqlcdb.New(s.pool)
	var list []sqlcdb.Curricula
	var err error
	if req.GetSubjectId() > 0 {
		list, err = q.ListCurriculaBySubject(ctx, int16(req.SubjectId))
	} else {
		list, err = q.ListCurricula(ctx)
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list curricula: %v", err)
	}
	resp := &knowledgev1.ListCurriculaResponse{}
	for _, c := range list {
		if req.Stage != "" && c.Stage != req.Stage {
			continue
		}
		resp.Curricula = append(resp.Curricula, curriculumToProto(c))
	}
	return resp, nil
}

func (s *KnowledgeServer) userSelections(ctx context.Context, uid uuid.UUID) (*knowledgev1.GetUserCurriculaResponse, error) {
	rows, err := sqlcdb.New(s.pool).ListUserCurricula(ctx, uid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list user curricula: %v", err)
	}
	resp := &knowledgev1.GetUserCurriculaResponse{}
	for _, r := range rows {
		resp.Selections = append(resp.Selections, &knowledgev1.UserCurriculum{
			SubjectId: int32(r.SubjectID), CurriculumId: int32(r.CurriculumID),
		})
	}
	return resp, nil
}

func (s *KnowledgeServer) GetUserCurricula(ctx context.Context, _ *knowledgev1.GetUserCurriculaRequest) (*knowledgev1.GetUserCurriculaResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	return s.userSelections(ctx, uid)
}

// SetUserCurriculum 设置 / 清除（curriculum_id=0）用户在某学科的教材版本。
// 只写 user_curricula，不触碰任何错题与其知识点关联。
func (s *KnowledgeServer) SetUserCurriculum(ctx context.Context, req *knowledgev1.SetUserCurriculumRequest) (*knowledgev1.GetUserCurriculaResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if req.GetSubjectId() < 1 || req.GetSubjectId() > 32767 {
		return nil, status.Error(codes.InvalidArgument, "subject_id must be between 1 and 32767")
	}
	q := sqlcdb.New(s.pool)
	switch {
	case req.CurriculumId == 0:
		if err := q.DeleteUserCurriculum(ctx, sqlcdb.DeleteUserCurriculumParams{
			UserID: uid, SubjectID: int16(req.SubjectId)}); err != nil {
			return nil, status.Errorf(codes.Internal, "clear user curriculum: %v", err)
		}
	case req.CurriculumId < 0 || req.CurriculumId > 32767:
		return nil, status.Error(codes.InvalidArgument, "invalid curriculum_id")
	default:
		c, err := q.GetCurriculum(ctx, int16(req.CurriculumId))
		if errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Error(codes.NotFound, "curriculum not found")
		}
		if err != nil {
			return nil, status.Errorf(codes.Internal, "get curriculum: %v", err)
		}
		if int32(c.SubjectID) != req.SubjectId {
			return nil, status.Error(codes.InvalidArgument, "curriculum does not belong to subject")
		}
		if c.Deprecated {
			return nil, status.Error(codes.FailedPrecondition, "curriculum is deprecated")
		}
		if err := q.UpsertUserCurriculum(ctx, sqlcdb.UpsertUserCurriculumParams{
			UserID: uid, SubjectID: c.SubjectID, CurriculumID: c.ID}); err != nil {
			return nil, status.Errorf(codes.Internal, "set user curriculum: %v", err)
		}
	}
	return s.userSelections(ctx, uid)
}

func (s *KnowledgeServer) GetKpMappings(ctx context.Context, req *knowledgev1.GetKpMappingsRequest) (*knowledgev1.GetKpMappingsResponse, error) {
	if _, err := userID(ctx); err != nil {
		return nil, err
	}
	rows, err := sqlcdb.New(s.pool).ListKpMappings(ctx, req.Id)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "kp mappings: %v", err)
	}
	resp := &knowledgev1.GetKpMappingsResponse{KpId: req.Id}
	for _, r := range rows {
		resp.Mappings = append(resp.Mappings, &knowledgev1.KpMapping{
			Kp: pointToProto(mappingRowPoint(r)), Relation: r.MappingRelation, Weight: r.MappingWeight,
		})
	}
	return resp, nil
}

func mappingRowPoint(r sqlcdb.ListKpMappingsRow) sqlcdb.KnowledgePoint {
	return sqlcdb.KnowledgePoint{
		ID: r.ID, SubjectID: r.SubjectID, ParentID: r.ParentID, Name: r.Name, Level: r.Level,
		GradeRange: r.GradeRange, Summary: r.Summary, Detail: r.Detail, SortOrder: r.SortOrder,
		Code: r.Code, Deprecated: r.Deprecated, CurriculumID: r.CurriculumID,
	}
}

// pickMappedInCurriculum 从映射行里选目标版本下的对端知识点（行已按 EQUIVALENT 优先、权重降序排序）。
func pickMappedInCurriculum(rows []sqlcdb.ListKpMappingsRow, curriculumID int16) (int64, bool) {
	for _, r := range rows {
		if r.CurriculumID.Valid && r.CurriculumID.Int16 == curriculumID {
			return r.ID, true
		}
	}
	return 0, false
}

// resolveDiagnosisRoot 诊断溯源起点：知识点不在用户所选版本时，换成所选版本下的映射点；
// 无选择 / 无映射 / 查询失败都返回原知识点（回退，不报错）。
func (s *KnowledgeServer) resolveDiagnosisRoot(ctx context.Context, uid uuid.UUID, kpID int64) int64 {
	q := sqlcdb.New(s.pool)
	p, err := q.GetPoint(ctx, kpID)
	if err != nil {
		return kpID
	}
	sel := s.selectedCurriculum(ctx, uid, p.SubjectID)
	if sel == 0 || (p.CurriculumID.Valid && p.CurriculumID.Int16 == sel) {
		return kpID
	}
	rows, err := q.ListKpMappings(ctx, kpID)
	if err != nil {
		return kpID
	}
	if id, ok := pickMappedInCurriculum(rows, sel); ok {
		return id
	}
	return kpID
}
