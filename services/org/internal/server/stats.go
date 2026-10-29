package server

import (
	"context"

	"google.golang.org/protobuf/types/known/timestamppb"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/services/org/internal/rbac"
	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

// GetClassStats 班级聚合统计：只返回聚合数字与知识点分布，不含任何学生个人明细。
func (s *OrgServer) GetClassStats(ctx context.Context, req *orgv1.GetClassStatsRequest) (*orgv1.ClassStats, error) {
	_, row, _, err := s.requireClass(ctx, req.ClassId, rbac.ClassStats, false)
	if err != nil {
		return nil, err
	}
	days := req.Days
	if days <= 0 {
		days = 7
	}
	if days > 90 {
		days = 90
	}
	top := req.Top
	if top <= 0 {
		top = 10
	}
	if top > 30 {
		top = 30
	}
	if req.SubjectId < 0 || req.SubjectId > 32767 {
		return nil, errBadRequest("subject_id 不合法")
	}
	subject := int16(req.SubjectId)
	p, at, err := s.loadOrBuildStats(ctx, row.ID, days, subject)
	if err != nil {
		return nil, err
	}
	out := &orgv1.ClassStats{
		ClassId: row.ID.String(), WindowDays: days, StudentCount: p.StudentCount,
		TotalMistakes: p.TotalMistakes, UnmasteredMistakes: p.Unmastered,
		NewMistakes: p.NewMistakes, MasteredInWindow: p.MasteredInWindow,
		ReviewsDone: p.ReviewsDone, StudentsReviewed: p.StudentsReviewed,
		OverdueReviews: p.Overdue, AggregateOnly: true, ReviewParticipationRate: p.Rate,
		Suppressed: p.Suppressed, MinCohort: int32(s.minCohort),
		SnapshotAt: timestamppb.New(at), MinTenureDays: int32(s.minTenureDays),
		CountsRounded: p.Rounded,
		WeakKps:       make([]*orgv1.ClassKpWeakness, 0, top),
	}
	if p.Rounded {
		out.RoundingStep = int32(s.roundStep)
	}
	for i, k := range p.Kps {
		if int32(i) >= top {
			break
		}
		out.WeakKps = append(out.WeakKps, &orgv1.ClassKpWeakness{
			KpId: k.KpID, KpName: k.KpName, StudentsAffected: k.StudentsAffected, MistakeCount: k.MistakeCount,
			UnmasteredCount: k.UnmasteredCount, TotalLapses: k.TotalLapses, WeaknessScore: k.WeaknessScore,
		})
	}
	return out, nil
}

// ListMemberMistakes 教师读学生错题题干：班级开关 + 学生单独同意缺一不可（默认关闭）。
func (s *OrgServer) ListMemberMistakes(ctx context.Context, req *orgv1.ListMemberMistakesRequest) (*orgv1.ListMemberMistakesResponse, error) {
	_, row, _, err := s.requireClass(ctx, req.ClassId, rbac.MistakeDetail, false)
	if err != nil {
		return nil, err
	}
	if s.mistakes == nil {
		return nil, errPrecond("UNAVAILABLE", "错题明细服务未配置")
	}
	target, err := parseID(req.UserId, "user_id")
	if err != nil {
		return nil, err
	}
	m, err := sqlcdb.New(s.pool).GetClassMember(ctx, sqlcdb.GetClassMemberParams{ClassID: row.ID, UserID: target})
	if err != nil || m.Role != rbac.Student {
		return nil, errNotFound("学生不在该班级")
	}
	if !row.AllowMistakeDetail {
		return nil, errForbidden("MISTAKE_DETAIL_DISABLED", "该班级未开启错题明细查看")
	}
	if !m.ShareMistakeDetail {
		return nil, errForbidden("MISTAKE_DETAIL_NOT_CONSENTED", "该学生未同意向老师开放错题内容")
	}
	limit := req.Limit
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	page, err := s.mistakes.ListMistakes(ctx, target, req.Cursor, limit)
	if err != nil {
		return nil, errInternal("list mistakes", err)
	}
	out := &orgv1.ListMemberMistakesResponse{NextCursor: page.NextCursor, HasMore: page.HasMore}
	for _, it := range page.Items {
		mm := &orgv1.MemberMistake{
			Id: it.GetId(), SubjectId: it.GetSubjectId(), KpIds: it.GetKpIds(),
			Mastery: it.GetMastery().String(), CreatedAt: timestamppb.New(it.GetCreatedAt().AsTime()),
			StemText: it.GetContent().GetStemText(), StemLatex: it.GetContent().GetStemLatex(),
		}
		out.Items = append(out.Items, mm)
	}
	return out, nil
}
