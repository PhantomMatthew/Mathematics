// Package server 实现 KnowledgeService gRPC 接口（ARCHITECTURE.md §10）。
package server

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"

	"github.com/google/uuid"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/education"
	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/repo"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/repo/sqlcdb"
)

// StatsProvider 个人染色数据源（mistake-svc gRPC 客户端实现；知识数据归本服务，错题统计归 mistake-svc）。
// 不可用时降级为 UNTOUCHED（染色是增强信息，不阻塞知识数据本身）。
type StatsProvider interface {
	GetKpStats(ctx context.Context, subjectID int32, kpIDs []int64) (map[int64]KpStat, error)
}

type KpStat struct {
	MistakeCount    int32
	UnmasteredCount int32
	TotalLapses     int64
}

type KnowledgeServer struct {
	knowledgev1.UnimplementedKnowledgeServiceServer
	pool     *pgxpool.Pool
	lineage  *repo.LineageRepo
	stats    StatsProvider
	profiles *subjectprofile.Registry
}

type Option func(*KnowledgeServer)

func WithSubjectProfiles(profiles *subjectprofile.Registry) Option {
	return func(s *KnowledgeServer) {
		if profiles != nil {
			s.profiles = profiles
		}
	}
}

func NewKnowledgeServer(pool *pgxpool.Pool, stats StatsProvider, options ...Option) *KnowledgeServer {
	s := &KnowledgeServer{pool: pool, lineage: repo.NewLineageRepo(pool), stats: stats, profiles: subjectprofile.Default()}
	for _, option := range options {
		option(s)
	}
	return s
}

func (s *KnowledgeServer) GetSubjectProfile(ctx context.Context, req *knowledgev1.GetSubjectProfileRequest) (*knowledgev1.SubjectProfile, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if req.GetSubjectId() < 1 || req.GetSubjectId() > 32767 {
		return nil, status.Error(codes.InvalidArgument, "subject_id must be between 1 and 32767")
	}
	subject, err := sqlcdb.New(s.pool).GetSubject(ctx, int16(req.SubjectId))
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "subject not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "get subject: %v", err)
	}
	stage := ""
	selected, err := sqlcdb.New(s.pool).GetUserCurriculum(ctx, sqlcdb.GetUserCurriculumParams{
		UserID: uid, SubjectID: subject.ID,
	})
	if err == nil {
		stage = selected.Stage
	} else if !errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Errorf(codes.Internal, "user curriculum: %v", err)
	}
	if !education.ValidStage(stage) {
		var grade pgtype.Int2
		err = s.pool.QueryRow(ctx, "SELECT grade FROM users WHERE id = $1", uid).Scan(&grade)
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return nil, status.Errorf(codes.Internal, "user grade: %v", err)
		}
		if grade.Valid {
			stage = education.StageForGrade(int(grade.Int16))
		}
	}
	p := s.profiles.ResolveForStage(subject.ID, subject.Name, stage)
	return &knowledgev1.SubjectProfile{
		SubjectId: int32(p.ID), Name: p.Name, Code: p.Code,
		GenerationInstructions:   p.GenerationInstructions,
		VerificationInstructions: p.VerificationInstructions,
		GradingInstructions:      p.GradingInstructions, Comparison: p.Comparison,
		PartialCredit: p.PartialCredit,
	}, nil
}

// userID 取已鉴权用户（拦截器注入；开发模式回退 x-user-id，见 pkg/auth）。
func userID(ctx context.Context) (uuid.UUID, error) {
	return auth.UserIDFromContext(ctx)
}

// ================= 知识树 =================

func (s *KnowledgeServer) GetTree(ctx context.Context, req *knowledgev1.GetTreeRequest) (*knowledgev1.GetTreeResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if req.CurriculumId < -1 || req.CurriculumId > 32767 {
		return nil, status.Error(codes.InvalidArgument, "invalid curriculum_id")
	}
	if req.SubjectId < 1 || req.SubjectId > 32767 {
		return nil, status.Error(codes.InvalidArgument, "invalid subject_id")
	}
	if req.Stage != "" && !education.ValidStage(req.Stage) {
		return nil, status.Error(codes.InvalidArgument, "stage must be primary, junior or senior")
	}
	q := sqlcdb.New(s.pool)

	version, err := q.GetCatalogVersion(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "catalog version: %v", err)
	}
	// 版本选择：显式指定 > 用户所选 > 全部版本（-1 强制全部）；所选版本无知识点时回退全部
	curriculumID := int16(req.CurriculumId)
	explicit := curriculumID > 0
	if req.CurriculumId == 0 {
		curriculumID = s.selectedCurriculum(ctx, uid, int16(req.SubjectId))
	} else if req.CurriculumId < 0 {
		curriculumID = 0
	}
	var stageCurricula map[int16]bool
	if req.Stage != "" {
		curricula, listErr := q.ListCurriculaBySubject(ctx, int16(req.SubjectId))
		if listErr != nil {
			return nil, status.Errorf(codes.Internal, "list stage curricula: %v", listErr)
		}
		stageCurricula = make(map[int16]bool)
		for _, c := range curricula {
			if c.Stage == req.Stage {
				stageCurricula[c.ID] = true
			}
		}
		if curriculumID > 0 && !stageCurricula[curriculumID] {
			if explicit {
				return nil, status.Error(codes.InvalidArgument, "curriculum does not belong to stage")
			}
			curriculumID = 0
		}
	}
	var points []sqlcdb.KnowledgePoint
	if curriculumID > 0 {
		points, err = q.ListPointsBySubjectCurriculum(ctx, sqlcdb.ListPointsBySubjectCurriculumParams{
			SubjectID: int16(req.SubjectId), CurriculumID: pgtype.Int2{Int16: curriculumID, Valid: true}})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "list points: %v", err)
		}
		if len(points) == 0 && !explicit {
			curriculumID = 0
		}
	}
	if curriculumID == 0 {
		points, err = q.ListPointsBySubject(ctx, int16(req.SubjectId))
		if err != nil {
			return nil, status.Errorf(codes.Internal, "list points: %v", err)
		}
	}
	if stageCurricula != nil {
		filtered := make([]sqlcdb.KnowledgePoint, 0, len(points))
		for _, p := range points {
			if p.CurriculumID.Valid && stageCurricula[p.CurriculumID.Int16] {
				filtered = append(filtered, p)
			}
		}
		points = filtered
	}

	// 染色数据（mistake-svc）；失败降级为空 map
	stats, _ := s.stats.GetKpStats(ctx, req.SubjectId, nil)

	// 保留原树层级，跨学段筛选不修改用户教材偏好或错题关联。
	byID := make(map[int64]*knowledgev1.KnowledgeNode, len(points))
	for _, p := range points {
		byID[p.ID] = &knowledgev1.KnowledgeNode{
			Kp:      pointToProto(p),
			Overlay: overlayFor(stats[p.ID]),
		}
	}
	var roots []*knowledgev1.KnowledgeNode
	for _, p := range points {
		node := byID[p.ID]
		if p.ParentID.Valid {
			if parent, ok := byID[p.ParentID.Int64]; ok {
				parent.Children = append(parent.Children, node)
				continue
			}
		}
		roots = append(roots, node)
	}
	// 父节点染色聚合：子节点薄弱向上冒泡（地图缩略视图用）
	for _, root := range roots {
		aggregateOverlay(root)
	}

	return &knowledgev1.GetTreeResponse{
		SubjectId:      req.SubjectId,
		CatalogVersion: version,
		Nodes:          roots,
		CurriculumId:   int32(curriculumID),
	}, nil
}

// aggregateOverlay 自底向上聚合计数，状态取子树中最差。
func aggregateOverlay(n *knowledgev1.KnowledgeNode) {
	for _, c := range n.Children {
		aggregateOverlay(c)
		n.Overlay.MistakeCount += c.Overlay.MistakeCount
		n.Overlay.UnmasteredCount += c.Overlay.UnmasteredCount
		if severity(c.Overlay.Status) > severity(n.Overlay.Status) {
			n.Overlay.Status = c.Overlay.Status
		}
	}
}

func severity(s knowledgev1.OverlayStatus) int {
	switch s {
	case knowledgev1.OverlayStatus_WEAK:
		return 3
	case knowledgev1.OverlayStatus_HAS_MISTAKES:
		return 2
	case knowledgev1.OverlayStatus_KP_MASTERED:
		return 1
	default:
		return 0
	}
}

func overlayFor(st KpStat) *knowledgev1.Overlay {
	o := &knowledgev1.Overlay{
		MistakeCount:    st.MistakeCount,
		UnmasteredCount: st.UnmasteredCount,
	}
	switch {
	case st.MistakeCount == 0:
		o.Status = knowledgev1.OverlayStatus_UNTOUCHED
	case st.UnmasteredCount == 0:
		o.Status = knowledgev1.OverlayStatus_KP_MASTERED
	case st.UnmasteredCount*2 >= st.MistakeCount: // 未掌握过半 = 薄弱
		o.Status = knowledgev1.OverlayStatus_WEAK
	default:
		o.Status = knowledgev1.OverlayStatus_HAS_MISTAKES
	}
	return o
}

// ================= 详情 =================

func (s *KnowledgeServer) GetPoint(ctx context.Context, req *knowledgev1.GetPointRequest) (*knowledgev1.KnowledgePointDetail, error) {
	if _, err := userID(ctx); err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	p, err := q.GetPoint(ctx, req.Id)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "knowledge point not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "get point: %v", err)
	}

	prereqs, err := q.ListPrereqEdges(ctx, req.Id)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "prereqs: %v", err)
	}
	successors, err := q.ListSuccessorEdges(ctx, req.Id)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "successors: %v", err)
	}

	stats, _ := s.stats.GetKpStats(ctx, int32(p.SubjectID), []int64{p.ID})

	detail := &knowledgev1.KnowledgePointDetail{
		Kp:      pointToProto(p),
		Summary: p.Summary.String,
		MyStats: overlayFor(stats[p.ID]),
	}
	for _, f := range jsonStrings(p.Detail, "formulas") {
		detail.Formulas = append(detail.Formulas, f)
	}
	for _, e := range jsonStrings(p.Detail, "examples") {
		detail.Examples = append(detail.Examples, e)
	}
	for _, r := range prereqs {
		detail.Prereqs = append(detail.Prereqs, pointToProto(r))
	}
	for _, sc := range successors {
		detail.Successors = append(detail.Successors, pointToProto(sc))
	}
	return detail, nil
}

// ================= 脉络（递归 CTE） =================

func (s *KnowledgeServer) GetLineage(ctx context.Context, req *knowledgev1.GetLineageRequest) (*knowledgev1.GetLineageResponse, error) {
	if _, err := userID(ctx); err != nil {
		return nil, err
	}
	maxDepth := int(req.MaxDepth)
	if maxDepth <= 0 || maxDepth > 6 {
		maxDepth = 6
	}

	resp := &knowledgev1.GetLineageResponse{RootId: req.Id}
	var kpIDs []int64

	if req.Direction == "" || req.Direction == "prereq" || req.Direction == "both" {
		rows, err := s.lineage.PrereqChain(ctx, req.Id, maxDepth)
		if err != nil {
			return nil, status.Errorf(codes.Internal, "prereq chain: %v", err)
		}
		for _, r := range rows {
			kpIDs = append(kpIDs, r.KpID)
		}
		stats, _ := s.stats.GetKpStats(ctx, 0, kpIDs)
		for _, r := range rows {
			resp.PrereqChain = append(resp.PrereqChain, &knowledgev1.LineageNode{
				Kp:       lineageKpProto(r),
				Depth:    int32(r.Depth),
				EdgeType: "PREREQUISITE",
				MyStatus: overlayFor(stats[r.KpID]).Status,
			})
		}
	}
	if req.Direction == "successors" || req.Direction == "both" || req.Direction == "" {
		rows, err := s.lineage.SuccessorChain(ctx, req.Id, maxDepth)
		if err != nil {
			return nil, status.Errorf(codes.Internal, "successor chain: %v", err)
		}
		var succIDs []int64
		for _, r := range rows {
			succIDs = append(succIDs, r.KpID)
		}
		stats, _ := s.stats.GetKpStats(ctx, 0, succIDs)
		for _, r := range rows {
			resp.Successors = append(resp.Successors, &knowledgev1.LineageNode{
				Kp:       lineageKpProto(r),
				Depth:    int32(r.Depth),
				EdgeType: "PREREQUISITE",
				MyStatus: overlayFor(stats[r.KpID]).Status,
			})
		}
	}
	return resp, nil
}

// ================= 薄弱前置诊断 =================

func (s *KnowledgeServer) GetDiagnosis(ctx context.Context, req *knowledgev1.GetDiagnosisRequest) (*knowledgev1.GetDiagnosisResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	rootID := s.resolveDiagnosisRoot(ctx, uid, req.Id)
	chain, err := s.lineage.PrereqChain(ctx, rootID, 6)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "prereq chain: %v", err)
	}
	if len(chain) == 0 && rootID != req.Id { // 映射点无前置：回退原知识点
		rootID = req.Id
		if chain, err = s.lineage.PrereqChain(ctx, rootID, 6); err != nil {
			return nil, status.Errorf(codes.Internal, "prereq chain: %v", err)
		}
	}
	if len(chain) == 0 {
		return &knowledgev1.GetDiagnosisResponse{KpId: req.Id, ResolvedKpId: rootID}, nil
	}

	kpIDs := make([]int64, len(chain))
	for i, r := range chain {
		kpIDs[i] = r.KpID
	}
	stats, err := s.stats.GetKpStats(ctx, 0, kpIDs)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "kp stats: %v", err)
	}

	resp := &knowledgev1.GetDiagnosisResponse{KpId: req.Id, ResolvedKpId: rootID}
	for _, r := range chain { // PrereqChain 已按深度降序（最基础的前置在前）
		st, ok := stats[r.KpID]
		if !ok || st.UnmasteredCount == 0 {
			continue
		}
		resp.WeakPrereqs = append(resp.WeakPrereqs, &knowledgev1.WeakPrereq{
			Kp:              lineageKpProto(r),
			Depth:           int32(r.Depth),
			UnmasteredCount: st.UnmasteredCount,
			TotalLapses:     st.TotalLapses,
		})
	}
	if len(resp.WeakPrereqs) > 0 {
		resp.Advice = fmt.Sprintf("建议从最基础的薄弱前置「%s」开始补强，再回头攻克当前知识点",
			resp.WeakPrereqs[0].Kp.Name)
	}
	return resp, nil
}

// GetKpPaths 知识点路径（§9.3 生成 prompt 上下文）：学科名起，" / " 分隔到目标知识点。
// 跨服务调用方：practice-svc 变式生成管线。
func (s *KnowledgeServer) GetKpPaths(ctx context.Context, req *knowledgev1.GetKpPathsRequest) (*knowledgev1.GetKpPathsResponse, error) {
	if _, err := userID(ctx); err != nil {
		return nil, err
	}
	resp := &knowledgev1.GetKpPathsResponse{Paths: map[int64]string{}}
	subjectNames := map[int16]string{}
	for _, id := range req.Ids {
		names, subjectID, err := s.lineage.AncestorPath(ctx, id)
		if err != nil {
			return nil, status.Errorf(codes.Internal, "ancestor path: %v", err)
		}
		if len(names) == 0 {
			continue // 未知 kp 跳过（调用方按缺失处理，不阻断整批）
		}
		subject, ok := subjectNames[subjectID]
		if !ok {
			subject, err = s.lineage.SubjectName(ctx, subjectID)
			if err != nil {
				return nil, status.Errorf(codes.Internal, "subject name: %v", err)
			}
			subjectNames[subjectID] = subject
		}
		resp.Paths[id] = subject + " / " + strings.Join(names, " / ")
	}
	return resp, nil
}

// ================= catalog 同步 =================

// CatalogPull 已迁至 catalog.go（增量 diff + 全量快照回退，SYNC_PROTOCOL.md §5.3）。

// ================= 辅助 =================

func pointToProto(p sqlcdb.KnowledgePoint) *knowledgev1.KnowledgePoint {
	kp := &knowledgev1.KnowledgePoint{
		Id:        p.ID,
		Code:      p.Code.String,
		SubjectId: int32(p.SubjectID),
		Name:      p.Name,
		Level:     int32(p.Level),
		SortOrder: p.SortOrder,
	}
	if p.CurriculumID.Valid {
		kp.CurriculumId = int32(p.CurriculumID.Int16)
	}
	if p.ParentID.Valid {
		kp.ParentId = &p.ParentID.Int64
	}
	// int4range 上界为开区间，输出时上界 -1 还原为闭区间语义 [起始年级, 结束年级]
	if p.GradeRange.Lower.Valid {
		kp.GradeRange = append(kp.GradeRange, p.GradeRange.Lower.Int32)
	}
	if p.GradeRange.Upper.Valid {
		kp.GradeRange = append(kp.GradeRange, p.GradeRange.Upper.Int32-1)
	}
	return kp
}

func lineageKpProto(r repo.LineageRow) *knowledgev1.KnowledgePoint {
	return &knowledgev1.KnowledgePoint{
		Id: r.KpID, Name: r.Name, Level: int32(r.Level), SubjectId: int32(r.SubjectID),
	}
}

func jsonStrings(raw []byte, key string) []string {
	if len(raw) == 0 {
		return nil
	}
	var m map[string]any
	if json.Unmarshal(raw, &m) != nil {
		return nil
	}
	var out []string
	if arr, ok := m[key].([]any); ok {
		for _, v := range arr {
			if s, ok := v.(string); ok {
				out = append(out, s)
			}
		}
	}
	return out
}
