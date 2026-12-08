// Package server 实现 PracticeService gRPC 接口（ARCHITECTURE.md §9.4）。
package server

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"log"
	"sort"
	"strings"
	"time"

	"github.com/google/uuid"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
	"github.com/phantommatthew/mathematics/services/practice/internal/grading"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

const defaultTemplateID = "subject_variant"

// generationRequestedPayload generation.requested 事件载荷：practice-svc 自产自消，
// 生成 worker 消费后立即跑一次批处理 tick（事件本身不带任务数据，仅作实时触发信号；
// key 用 user_id 保证同用户分区有序）。
type generationRequestedPayload struct {
	UserID uuid.UUID `json:"user_id"`
	SetID  uuid.UUID `json:"set_id"`
}

// defaultDailyGenerateLimit 每日生成配额默认值（§9.5 免费用户每日限次；
// cmd 可用 WithDailyGenerateLimit 从环境变量覆盖；会员差异化配额待用户体系支持）
const defaultDailyGenerateLimit int32 = 3

// MistakeClient 跨服务调用 mistake-svc（实现：internal/clients.MistakeClient）。
// 用于 KP/SMART 组卷取错题、ConvertItemToMistake 答错转错题闭环。
type MistakeClient interface {
	GetMistake(ctx context.Context, id uuid.UUID) (*mistakev1.Mistake, error)
	CreateMistake(ctx context.Context, req *mistakev1.CreateMistakeRequest) (*mistakev1.Mistake, error)
	ListMistakes(ctx context.Context, req *mistakev1.ListMistakesRequest) (*mistakev1.ListMistakesResponse, error)
}

// ReviewDueProvider 跨服务调用 review-svc（实现：internal/clients.ReviewClient）。
// SMART 组卷取「到期未掌握」队列（§9.4）。
type ReviewDueProvider interface {
	DueQueue(ctx context.Context, userID uuid.UUID, limit int32) ([]*reviewv1.TodayQueueItem, error)
}

type PracticeServer struct {
	practicev1.UnimplementedPracticeServiceServer
	pool               *pgxpool.Pool
	mistake            MistakeClient
	review             ReviewDueProvider
	subjects           subjectprofile.Provider
	snapshots          ContentSnapshotter
	dailyGenerateLimit int32
}

func WithSubjectProvider(provider subjectprofile.Provider) func(*PracticeServer) {
	return func(s *PracticeServer) { s.subjects = provider }
}

// WithDailyGenerateLimit 覆盖每日生成配额（cmd 从环境变量注入）。
func WithDailyGenerateLimit(n int32) func(*PracticeServer) {
	return func(s *PracticeServer) {
		if n > 0 {
			s.dailyGenerateLimit = n
		}
	}
}

// WithReviewDueProvider 注入 review-svc 到期队列源（SMART 组卷；未注入时降级低掌握度路径）。
func WithReviewDueProvider(r ReviewDueProvider) func(*PracticeServer) {
	return func(s *PracticeServer) { s.review = r }
}

func NewPracticeServer(pool *pgxpool.Pool, mistake MistakeClient, opts ...func(*PracticeServer)) *PracticeServer {
	s := &PracticeServer{pool: pool, mistake: mistake, dailyGenerateLimit: defaultDailyGenerateLimit}
	for _, o := range opts {
		o(s)
	}
	return s
}

// userID 取已鉴权用户（拦截器注入；开发模式回退 x-user-id，见 pkg/auth）。
func userID(ctx context.Context) (uuid.UUID, error) {
	return auth.UserIDFromContext(ctx)
}

// ================= 套卷生命周期 =================

func (s *PracticeServer) CreatePracticeSet(ctx context.Context, req *practicev1.CreatePracticeSetRequest) (*practicev1.CreatePracticeSetResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if req == nil {
		return nil, status.Error(codes.InvalidArgument, "practice set request required")
	}
	if req.GetCheckRequestId() != "" {
		return s.createCheckPracticeSet(ctx, uid, req)
	}
	if req.Source == practicev1.PracticeSource_BANK || req.GetBankRequestId() != "" || req.GetBankPaperId() != "" || len(req.GetBankProblems()) > 0 {
		if req.Source != practicev1.PracticeSource_BANK {
			return nil, status.Error(codes.InvalidArgument, "unknown source")
		}
		return s.createBankPracticeSet(ctx, uid, req)
	}

	// 生成配额：每次组卷消耗一次（§9.5），在跨服务取数前拦截
	today, err := sqlcdb.New(s.pool).CountSetsCreatedToday(ctx, uid)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "count today sets: %v", err)
	}
	if today >= int64(s.dailyGenerateLimit) {
		return nil, status.Errorf(codes.ResourceExhausted,
			"QUOTA_EXCEEDED: 今日生成次数已达上限（%d 次），明天再来吧", s.dailyGenerateLimit)
	}

	per := req.PerMistake
	if per <= 0 {
		per = 2
	}
	if per > 5 {
		per = 5
	}

	var mistakeIDs []uuid.UUID
	switch req.Source {
	case practicev1.PracticeSource_MANUAL:
		if len(req.MistakeIds) == 0 {
			return nil, status.Error(codes.InvalidArgument, "MANUAL 来源必须提供 mistake_ids")
		}
		for _, idStr := range req.MistakeIds {
			id, err := uuid.Parse(idStr)
			if err != nil {
				return nil, status.Error(codes.InvalidArgument, "invalid mistake_id: "+idStr)
			}
			mistakeIDs = append(mistakeIDs, id)
		}
	case practicev1.PracticeSource_KP:
		if req.KpId == 0 {
			return nil, status.Error(codes.InvalidArgument, "KP 来源必须提供 kp_id")
		}
		ids, err := s.collectSourceMistakes(ctx, req.Source, req.KpId)
		if err != nil {
			return nil, err
		}
		mistakeIDs = ids
	case practicev1.PracticeSource_SMART:
		ids, err := s.collectSmartMistakes(ctx, uid)
		if err != nil {
			return nil, err
		}
		mistakeIDs = ids
	default:
		return nil, status.Error(codes.InvalidArgument, "unknown source")
	}

	// 跨服务调用完成后才开库事务，避免长事务持有连接
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)

	total := int16(len(mistakeIDs) * int(per))
	set, err := q.InsertPracticeSet(ctx, sqlcdb.InsertPracticeSetParams{
		UserID: uid, Title: pgtype.Text{}, Source: req.Source.String(),
		SubjectID: pgtype.Int2{}, TotalCount: total,
		TimeLimitS: pgtype.Int4{Int32: req.GetTimeLimitS(), Valid: req.TimeLimitS != nil},
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "insert set: %v", err)
	}

	for _, mid := range mistakeIDs {
		if _, err := q.InsertGenerationTask(ctx, sqlcdb.InsertGenerationTaskParams{
			UserID: uid, MistakeID: mid, GenType: "VARIANT", Count: int16(per),
			TemplateID:    pgtype.Text{String: defaultTemplateID, Valid: true},
			TemplateVer:   pgtype.Int4{Int32: 1, Valid: true},
			PracticeSetID: pgtype.UUID{Bytes: set.ID, Valid: true},
		}); err != nil {
			return nil, status.Errorf(codes.Internal, "insert generation task: %v", err)
		}
	}

	// 组卷任务落库与触发事件同事务（§5.3 outbox）：relay 投递 Kafka 后
	// 生成 worker 实时开跑，30s 轮询仅作兜底（Kafka 未配置时纯轮询链路不变）
	e, err := eventbus.NewEvent(eventbus.TopicGenerationRequested, generationRequestedPayload{
		UserID: uid, SetID: set.ID,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "build generation.requested event: %v", err)
	}
	if err := (outbox.Publisher{}).PublishTx(ctx, tx, eventbus.TopicGenerationRequested, uid.String(), e); err != nil {
		return nil, status.Errorf(codes.Internal, "publish generation.requested event: %v", err)
	}

	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}
	return &practicev1.CreatePracticeSetResponse{
		SetId:  set.ID.String(),
		Status: practicev1.PracticeSetStatus_GENERATING,
	}, nil
}

// maxSourceMistakes KP/SMART 组卷的错题上限（每题 per_mistake 道变式）。
const maxSourceMistakes = 10

// smartQueueLimit SMART 取到期队列的上限（过滤掌握度后再截 Top N）。
const smartQueueLimit = 50

// collectSmartMistakes SMART 智能组卷（§9.4 规则引擎）：到期未掌握 × 高遗忘。
// review-svc 到期队列 ∩（UNMASTERED/REVIEWING），按 lapse_count 降序（高频错）、
// 到期时间升序取 Top N；review 源未配置时降级为全学科低掌握度 Top N。
func (s *PracticeServer) collectSmartMistakes(ctx context.Context, uid uuid.UUID) ([]uuid.UUID, error) {
	if s.review == nil {
		return s.collectSourceMistakes(ctx, practicev1.PracticeSource_SMART, 0)
	}
	items, err := s.review.DueQueue(ctx, uid, smartQueueLimit)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "due queue: %v", err)
	}
	sort.SliceStable(items, func(i, j int) bool {
		a, b := items[i].Plan, items[j].Plan
		if a.LapseCount != b.LapseCount {
			return a.LapseCount > b.LapseCount // lapse 降序（高频错优先）
		}
		return a.NextReviewAt.AsTime().Before(b.NextReviewAt.AsTime()) // 同频次到期早优先
	})

	seen := make(map[uuid.UUID]struct{})
	var ids []uuid.UUID
	for _, it := range items {
		m := it.Plan.Mastery
		if m != commonv1.MasteryStatus_UNMASTERED && m != commonv1.MasteryStatus_REVIEWING {
			continue
		}
		id, err := uuid.Parse(it.MistakeId)
		if err != nil {
			continue
		}
		if _, dup := seen[id]; dup {
			continue
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
		if len(ids) >= maxSourceMistakes {
			break
		}
	}
	if len(ids) == 0 {
		return nil, status.Error(codes.FailedPrecondition, "今日没有到期未掌握的错题，去录入新错题或明天再来吧")
	}
	return ids, nil
}

// collectSourceMistakes 经 mistake-svc 收集低掌握度错题：UNMASTERED 与 REVIEWING
// 两次调用合并去重（ARCHITECTURE.md §9.4：该知识点/全学科下掌握度低的错题）。
func (s *PracticeServer) collectSourceMistakes(ctx context.Context, src practicev1.PracticeSource, kpID int64) ([]uuid.UUID, error) {
	if s.mistake == nil {
		return nil, status.Error(codes.Unimplemented, "mistake-svc 客户端未配置")
	}
	seen := make(map[uuid.UUID]struct{})
	var ids []uuid.UUID
	for _, mastery := range []commonv1.MasteryStatus{
		commonv1.MasteryStatus_UNMASTERED, commonv1.MasteryStatus_REVIEWING,
	} {
		listReq := &mistakev1.ListMistakesRequest{
			Mastery:  mastery,
			Archived: "exclude", // 归档错题不进入 KP/全学科组卷（MANUAL 显式 ids 例外）
			Page:     &commonv1.PageRequest{Limit: maxSourceMistakes},
		}
		if src == practicev1.PracticeSource_KP {
			listReq.KpId = kpID
		}
		resp, err := s.mistake.ListMistakes(ctx, listReq)
		if err != nil {
			return nil, status.Errorf(codes.Internal, "list mistakes: %v", err)
		}
		for _, mk := range resp.Items {
			id, err := uuid.Parse(mk.Id)
			if err != nil {
				continue
			}
			if _, dup := seen[id]; dup {
				continue
			}
			seen[id] = struct{}{}
			ids = append(ids, id)
			if len(ids) >= maxSourceMistakes {
				return ids, nil
			}
		}
	}
	if len(ids) == 0 {
		return nil, status.Error(codes.FailedPrecondition, "没有符合条件的错题（未掌握/复习中）")
	}
	return ids, nil
}

func (s *PracticeServer) GetPracticeSet(ctx context.Context, req *practicev1.GetPracticeSetRequest) (*practicev1.GetPracticeSetResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	id, err := uuid.Parse(req.Id)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid id")
	}
	q := sqlcdb.New(s.pool)
	set, err := q.GetPracticeSet(ctx, sqlcdb.GetPracticeSetParams{ID: id, UserID: uid})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, status.Error(codes.NotFound, "practice set not found")
	}
	if err != nil {
		return nil, status.Errorf(codes.Internal, "get set: %v", err)
	}
	if set.Status == sqlcdb.PracticeStatusGENERATING {
		return &practicev1.GetPracticeSetResponse{Set: setToProto(set)}, nil
	}

	// 首次打开即进入答题中
	if set.Status == sqlcdb.PracticeStatusREADY {
		_ = q.SetPracticeSetInProgress(ctx, id)
		set.Status = sqlcdb.PracticeStatusINPROGRESS
	}

	items, err := q.ListSetItems(ctx, id)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list items: %v", err)
	}
	if len(items) > 0 && set.Status == sqlcdb.PracticeStatusINPROGRESS {
		if _, err := s.pool.Exec(ctx, `UPDATE practice_sets
			SET first_opened_at=coalesce(first_opened_at,clock_timestamp())
			WHERE id=$1 AND user_id=$2 AND status IN ('READY','IN_PROGRESS') AND first_opened_at IS NULL`, id, uid); err != nil {
			return nil, status.Errorf(codes.Internal, "record practice exposure: %v", err)
		}
	}

	resp := &practicev1.GetPracticeSetResponse{Set: setToProto(set)}
	finished := set.Status == sqlcdb.PracticeStatusFINISHED
	for _, it := range items {
		resp.Items = append(resp.Items, &practicev1.PracticeItemView{
			ItemId:    it.ItemID.String(),
			Seq:       int32(it.Seq),
			ProblemId: it.ProblemID.String(),
			// 安全约束：判分前剥离答案与解析（openapi.yaml /practice/sets/{id} 注释）
			Problem:         sanitizeContent(it.Content, finished),
			SourceMistakeId: uuidText(it.SourceMistakeID),
			PartLabel:       it.PartLabel.String,
			MaxScore:        storedMax(it.MaxScore),
			GroupSeq:        int32(it.GroupSeq.Int16),
			BankContentId:   uuidText(it.BankContentID),
		})
	}
	return resp, nil
}

// sanitizeContent 答题视图脱敏：未交卷时清空答案/解析字段
func sanitizeContent(raw []byte, reveal bool) *commonv1.ProblemContent {
	var c map[string]any
	if json.Unmarshal(raw, &c) != nil {
		return &commonv1.ProblemContent{}
	}
	pc := &commonv1.ProblemContent{
		StemText:  strOf(c, "stem_text"),
		StemLatex: strOf(c, "stem_latex"),
	}
	if imgs, ok := c["images"].([]any); ok {
		for _, im := range imgs {
			if s, ok := im.(string); ok {
				pc.Images = append(pc.Images, s)
			}
		}
	}
	if opts, ok := c["options"].([]any); ok {
		for _, o := range opts {
			if om, ok := o.(map[string]any); ok {
				pc.Options = append(pc.Options, &commonv1.Option{
					Key: strOf(om, "key"), Text: strOf(om, "text"),
				})
			}
		}
	}
	if blocks, ok := c["code_blocks"].([]any); ok {
		for _, block := range blocks {
			if fields, ok := block.(map[string]any); ok {
				pc.CodeBlocks = append(pc.CodeBlocks, &commonv1.CodeBlock{
					Language: strOf(fields, "language"), Source: strOf(fields, "source"), Caption: strOf(fields, "caption"),
				})
			}
		}
	}
	pc.AnswerType = strOf(c, "answer_type")
	pc.PartPromptText = strOf(c, "part_prompt_text")
	pc.PartPromptLatex = strOf(c, "part_prompt_latex")
	if reveal {
		pc.Answer = strOf(c, "answer")
		pc.Analysis = strOf(c, "analysis")
		if rubric, ok := c["rubric"].([]any); ok {
			for _, item := range rubric {
				fields, ok := item.(map[string]any)
				if !ok {
					continue
				}
				score, _ := fields["score"].(float64)
				pc.Rubric = append(pc.Rubric, &commonv1.RubricItem{Point: strOf(fields, "point"), Score: score})
			}
		}
	}
	return pc
}

func strOf(m map[string]any, key string) string {
	if v, ok := m[key].(string); ok {
		return v
	}
	return ""
}

// setCursor 套卷列表游标：base64url("<RFC3339Nano created_at>|<id>")，与 (created_at, id) 全序对应。
func encodeSetCursor(s sqlcdb.PracticeSet) string {
	return base64.RawURLEncoding.EncodeToString(
		[]byte(s.CreatedAt.UTC().Format(time.RFC3339Nano) + "|" + s.ID.String()))
}

func decodeSetCursor(raw string) (time.Time, uuid.UUID, error) {
	b, err := base64.RawURLEncoding.DecodeString(raw)
	if err != nil {
		return time.Time{}, uuid.Nil, err
	}
	ts, idStr, ok := strings.Cut(string(b), "|")
	if !ok {
		return time.Time{}, uuid.Nil, errors.New("bad cursor format")
	}
	t, err := time.Parse(time.RFC3339Nano, ts)
	if err != nil {
		return time.Time{}, uuid.Nil, err
	}
	id, err := uuid.Parse(idStr)
	return t, id, err
}

func (s *PracticeServer) ListPracticeSets(ctx context.Context, req *practicev1.ListPracticeSetsRequest) (*practicev1.ListPracticeSetsResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	q := sqlcdb.New(s.pool)
	limit := req.Page.GetLimit()
	if limit <= 0 || limit > 100 {
		limit = 20
	}

	var rows []sqlcdb.PracticeSet
	if cur := req.Page.GetCursor(); cur != "" {
		ts, id, err := decodeSetCursor(cur)
		if err != nil {
			return nil, status.Error(codes.InvalidArgument, "invalid cursor")
		}
		rows, err = q.ListPracticeSetsBefore(ctx, sqlcdb.ListPracticeSetsBeforeParams{
			UserID: uid, CreatedAt: ts, ID: id, IncludeBank: req.IncludeBank, Lim: limit + 1, // 多取 1 条判 has_more
		})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "list sets: %v", err)
		}
	} else {
		rows, err = q.ListPracticeSets(ctx, sqlcdb.ListPracticeSetsParams{UserID: uid, IncludeBank: req.IncludeBank, Lim: limit + 1})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "list sets: %v", err)
		}
	}

	resp := &practicev1.ListPracticeSetsResponse{Page: &commonv1.PageResponse{}}
	if len(rows) > int(limit) { // 还有下一页：吐出 next_cursor，截掉多取的那条
		resp.Page.NextCursor = encodeSetCursor(rows[limit-1])
		rows = rows[:limit]
	}
	for _, row := range rows {
		resp.Items = append(resp.Items, setToProto(row))
	}
	return resp, nil
}

// ================= 交卷与判分 =================

// practiceGradedPayload practice.graded 事件载荷（§5.2）：review-svc 消费回灌掌握度（§8.4）。
// 每道已判分题目一条；key 用 user_id 保证同用户事件分区有序。
type practiceGradedPayload struct {
	UserID    uuid.UUID `json:"user_id"`
	MistakeID uuid.UUID `json:"mistake_id"` // practice_items.mistake_id（源错题冗余）
	IsCorrect bool      `json:"is_correct"`
	AttemptID uuid.UUID `json:"attempt_id"`
}

// gradingRequestedPayload grading.requested 事件载荷：practice-svc 自产自消，
// 判分 grader 消费后立即跑一次判分 tick（仅作实时触发信号；key 用 user_id 保证分区有序）。
type gradingRequestedPayload struct {
	UserID uuid.UUID `json:"user_id"`
	SetID  uuid.UUID `json:"set_id"`
}

func (s *PracticeServer) SubmitAnswers(ctx context.Context, req *practicev1.SubmitAnswersRequest) (*practicev1.SubmitAnswersResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	setID, err := uuid.Parse(req.SetId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid set_id")
	}
	set, err := sqlcdb.New(s.pool).GetPracticeSet(ctx,
		sqlcdb.GetPracticeSetParams{ID: setID, UserID: uid})
	if err != nil {
		return nil, status.Error(codes.NotFound, "practice set not found")
	}
	// 状态守卫：仅 READY/IN_PROGRESS 可交卷；FINISHED 套卷再交卷会直接拒绝
	// （防重试/并发提交重复累加作答与事件；GENERATING/FAILED 亦不可交）
	if set.Status != sqlcdb.PracticeStatusREADY && set.Status != sqlcdb.PracticeStatusINPROGRESS {
		return nil, status.Errorf(codes.FailedPrecondition,
			"SET_NOT_SUBMITTABLE: 套卷状态 %s 不可交卷", set.Status)
	}

	// Resolve per problem, not per set: SMART/MANUAL sets can mix subjects.
	subjects := make(map[int16]subjectprofile.Profile)
	submitted := make(map[string]bool, len(req.Answers))
	for _, ans := range req.Answers {
		if id, err := uuid.Parse(ans.ItemId); err == nil {
			submitted[id.String()] = true
		}
	}
	items, err := sqlcdb.New(s.pool).ListSetItems(ctx, setID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list submission items: %v", err)
	}
	for _, item := range items {
		if !submitted[item.ItemID.String()] {
			continue
		}
		if !item.SubjectID.Valid || s.subjects == nil {
			return nil, status.Error(codes.FailedPrecondition, "SUBJECT_UNAVAILABLE: 题目缺少学科元数据或学科服务未配置")
		}
		if _, ok := subjects[item.SubjectID.Int16]; ok {
			continue
		}
		profile, err := s.subjects.GetSubjectProfile(ctx, uid, item.SubjectID.Int16)
		if err != nil {
			return nil, status.Errorf(codes.Unavailable, "load subject profile: %v", err)
		}
		if profile.ID != item.SubjectID.Int16 || profile.Name == "" {
			return nil, status.Error(codes.FailedPrecondition, "invalid subject profile")
		}
		subjects[profile.ID] = profile
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "begin tx: %v", err)
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)

	set, err = q.GetPracticeSetForUpdate(ctx, sqlcdb.GetPracticeSetForUpdateParams{ID: setID, UserID: uid})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "lock set: %v", err)
	}
	if set.Status != sqlcdb.PracticeStatusREADY && set.Status != sqlcdb.PracticeStatusINPROGRESS {
		return nil, status.Errorf(codes.FailedPrecondition, "SET_NOT_SUBMITTABLE: 套卷状态 %s 不可交卷", set.Status)
	}
	var gradedAuto, pendingLLM int32
	for _, ans := range req.Answers {
		itemID, err := uuid.Parse(ans.ItemId)
		if err != nil {
			continue
		}
		item, err := q.GetSetItem(ctx, itemID)
		if err != nil || item.SetID != setID {
			continue // 非本套卷的作答忽略
		}

		// 幂等锚点：客户端 attempt_id（重试/双击复用同一 id）→ ON CONFLICT 跳过；
		// 空 id（老客户端）服务端现生成，无幂等保护（行为同旧版）
		attemptID, err := uuid.Parse(ans.AttemptId)
		if ans.AttemptId == "" || err != nil {
			attemptID = uuid.New()
		}
		if _, err := q.InsertAttempt(ctx, sqlcdb.InsertAttemptParams{
			ID: attemptID, ItemID: itemID, ProblemID: item.ProblemID, UserID: uid,
			UserAnswer: pgtype.Text{String: ans.UserAnswer, Valid: true},
			DurationMs: pgtype.Int4{Int32: ans.DurationMs, Valid: ans.DurationMs > 0},
		}); err != nil {
			// ON CONFLICT (id) DO NOTHING 命中 = 该作答已入库（重复提交/重试），
			// 跳过——不重复判分、不重复发 practice.graded 事件
			// （与 grader 的条件回写幂等等价，§9 闭环一致；与离线同步 mutation_id 同源）
			if errors.Is(err, pgx.ErrNoRows) {
				continue
			}
			return nil, status.Errorf(codes.Internal, "insert attempt: %v", err)
		}

		// 客观题即时判分；主观题留 NULL，由判分 worker 异步处理
		// （internal/worker/grader.go：回写 + practice.graded 事件 + 完结套卷同一事务）
		content := mustJSON(item.Content)
		profile, ok := subjects[item.SubjectID.Int16]
		if !item.SubjectID.Valid || !ok {
			return nil, status.Error(codes.FailedPrecondition, "submission subject changed")
		}
		if correct, automatic := grading.Objective(profile, content, ans.UserAnswer); automatic {
			if err := q.UpdateAttemptGrading(ctx, sqlcdb.UpdateAttemptGradingParams{
				ID:        attemptID,
				IsCorrect: pgtype.Bool{Bool: correct, Valid: true},
				GradedBy:  pgtype.Text{String: "AUTO", Valid: true},
			}); err != nil {
				return nil, status.Errorf(codes.Internal, "grade attempt: %v", err)
			}
			if item.SourceMistakeID.Valid {
				// 判分落库与事件同事务（§5.3 outbox），relay 异步投递 Kafka
				e, err := eventbus.NewEvent(eventbus.TopicPracticeGraded, practiceGradedPayload{
					UserID: uid, MistakeID: item.SourceMistakeID.Bytes, IsCorrect: correct, AttemptID: attemptID,
				})
				if err != nil {
					return nil, status.Errorf(codes.Internal, "build graded event: %v", err)
				}
				if err := (outbox.Publisher{}).PublishTx(ctx, tx, eventbus.TopicPracticeGraded, uid.String(), e); err != nil {
					return nil, status.Errorf(codes.Internal, "publish graded event: %v", err)
				}
			}
			gradedAuto++
		} else {
			pendingLLM++
		}
	}

	// 即时算分 + 无待判主观题时直接完结套卷
	counts, err := q.CountSetAttemptsGraded(ctx, sqlcdb.CountSetAttemptsGradedParams{SetID: setID, UserID: uid})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "count attempts: %v", err)
	}
	var score float64
	denom := counts.Weight
	if denom <= 0 && counts.Graded > 0 {
		denom = float64(counts.Graded)
	}
	if denom > 0 {
		score = counts.Earned / denom * 100
	}
	pending, err := q.CountSetPendingAttempts(ctx, setID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "count pending attempts: %v", err)
	}
	if pending == 0 && counts.Graded > 0 {
		if err := q.FinishPracticeSet(ctx, sqlcdb.FinishPracticeSetParams{
			ID: setID, Score: pgtype.Float4{Float32: float32(score), Valid: true},
		}); err != nil {
			return nil, status.Errorf(codes.Internal, "finish set: %v", err)
		}
	}

	// 有主观题待判：同事务发 grading.requested，判分 grader 实时开跑（30s 轮询兜底）
	if pendingLLM > 0 {
		e, err := eventbus.NewEvent(eventbus.TopicGradingRequested, gradingRequestedPayload{
			UserID: uid, SetID: setID,
		})
		if err != nil {
			return nil, status.Errorf(codes.Internal, "build grading.requested event: %v", err)
		}
		if err := (outbox.Publisher{}).PublishTx(ctx, tx, eventbus.TopicGradingRequested, uid.String(), e); err != nil {
			return nil, status.Errorf(codes.Internal, "publish grading.requested event: %v", err)
		}
	}

	if err := tx.Commit(ctx); err != nil {
		return nil, status.Errorf(codes.Internal, "commit: %v", err)
	}

	return &practicev1.SubmitAnswersResponse{
		GradedAuto:       gradedAuto,
		PendingLlm:       int32(pending),
		PreliminaryScore: score,
	}, nil
}

func (s *PracticeServer) GetResult(ctx context.Context, req *practicev1.GetResultRequest) (*practicev1.GetResultResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	id, err := uuid.Parse(req.Id)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid id")
	}
	q := sqlcdb.New(s.pool)
	set, err := q.GetPracticeSet(ctx, sqlcdb.GetPracticeSetParams{ID: id, UserID: uid})
	if err != nil {
		return nil, status.Error(codes.NotFound, "practice set not found")
	}
	items, err := q.ListSetItems(ctx, id)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list items: %v", err)
	}
	attempts, err := q.ListSetAttempts(ctx, sqlcdb.ListSetAttemptsParams{SetID: id, UserID: uid})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list attempts: %v", err)
	}
	byItem := make(map[uuid.UUID]sqlcdb.PracticeAttempt, len(attempts))
	for _, a := range attempts {
		byItem[a.ItemID] = a
	}

	reviews, err := q.ListSetAttemptReviews(ctx, sqlcdb.ListSetAttemptReviewsParams{SetID: id, UserID: uid})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "list reviews: %v", err)
	}
	byAttempt := make(map[uuid.UUID]sqlcdb.ListSetAttemptReviewsRow, len(reviews))
	for _, review := range reviews {
		byAttempt[review.AttemptID] = review
	}
	maxTotal, err := q.SumSetMaxScore(ctx, id)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "sum max score: %v", err)
	}

	resp := &practicev1.GetResultResponse{Set: setToProto(set), MaxTotal: &maxTotal}
	var earned float64
	var graded int32
	// 脱敏与 GetPracticeSet 对齐：未交卷（非 FINISHED）不泄答案/解析——
	// 成绩单接口不能成为绕过答题过程的答案通道
	reveal := set.Status == sqlcdb.PracticeStatusFINISHED
	for _, it := range items {
		ri := &practicev1.PracticeResultItem{
			ItemId:            it.ItemID.String(),
			Seq:               int32(it.Seq),
			Problem:           sanitizeContent(it.Content, reveal),
			SourceMistakeId:   uuidText(it.SourceMistakeID),
			AiGeneratedNotice: !it.BankContentID.Valid,
			PartLabel:         it.PartLabel.String,
			MaxScore:          storedMax(it.MaxScore),
		}
		if a, ok := byItem[it.ItemID]; ok {
			ri.AttemptId = a.ID.String()
			ri.UserAnswer = a.UserAnswer.String
			ri.Provisional = a.Provisional
			if a.IsCorrect.Valid {
				ri.IsCorrect = &a.IsCorrect.Bool
				// 得分率：人工评分优先，其次作答得分率，再按对错折算。
				ratio := effectiveRatio(a)
				if review, ok := byAttempt[a.ID]; ok {
					ratio = review.ScoreRatio
					ri.Review = &practicev1.AttemptReview{
						AttemptId: review.AttemptID.String(), ReviewerId: review.ReviewerID.String(),
						ScoreRatio: review.ScoreRatio, Comment: review.Comment, Version: review.Version,
					}
				}
				ri.ScoreRatio = &ratio
				earned += ratio * itemWeight(it.MaxScore)
				graded++
				if reveal {
					ri.GradingComment = a.GradingComment.String
					ri.Rubric = rubricToProto(a.Rubric)
				}
			}
			ri.GradedBy = a.GradedBy.String
			ri.DurationMs = a.DurationMs.Int32
		}
		resp.Items = append(resp.Items, ri)
	}
	if graded > 0 {
		resp.Earned, resp.Total = &earned, &graded
	}
	return resp, nil
}

// effectiveRatio 已判分作答的得分率（调用方保证 is_correct 已判）。
func effectiveRatio(a sqlcdb.PracticeAttempt) float64 {
	if a.ScoreRatio.Valid {
		return a.ScoreRatio.Float64
	}
	if a.IsCorrect.Bool {
		return 1
	}
	return 0
}

// rubricToProto 解码落库的得分点；畸形/空返回 nil（成绩单照常展示总分）。
func rubricToProto(raw []byte) []*practicev1.RubricPoint {
	if len(raw) == 0 {
		return nil
	}
	var points []struct {
		Point   string `json:"point"`
		Awarded bool   `json:"awarded"`
		Reason  string `json:"reason"`
	}
	if err := json.Unmarshal(raw, &points); err != nil {
		return nil
	}
	out := make([]*practicev1.RubricPoint, 0, len(points))
	for _, p := range points {
		out = append(out, &practicev1.RubricPoint{Point: p.Point, Awarded: p.Awarded, Reason: p.Reason})
	}
	return out
}

// ================= 反馈与闭环 =================

func (s *PracticeServer) ReportProblem(ctx context.Context, req *practicev1.ReportProblemRequest) (*practicev1.ReportProblemResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	pid, err := uuid.Parse(req.ProblemId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid problem_id")
	}
	if err := sqlcdb.New(s.pool).FlagProblem(ctx,
		sqlcdb.FlagProblemParams{ID: pid, UserID: uid}); err != nil {
		return nil, status.Errorf(codes.Internal, "flag problem: %v", err)
	}
	// 举报审核出口（MVP）：日志关键字告警 + internal ops 面（PracticeOpsService）列表/下架/恢复；管理后台审核队列属 V2 toB 范畴
	log.Printf("题目举报待审核: problem=%s reporter=%s", pid, uid)
	return &practicev1.ReportProblemResponse{}, nil
}

// ConvertItemToMistake 答错转错题闭环（§8.4）：复制变式题内容 + 源错题知识点标注，
// 经 mistake-svc CreateMistake 建错题，新错题随 user_data 域 sync 下行到客户端。
func (s *PracticeServer) ConvertItemToMistake(ctx context.Context, req *practicev1.ConvertItemToMistakeRequest) (*practicev1.ConvertItemToMistakeResponse, error) {
	uid, err := userID(ctx)
	if err != nil {
		return nil, err
	}
	if s.mistake == nil {
		return nil, status.Error(codes.Unimplemented, "mistake-svc 客户端未配置")
	}
	itemID, err := uuid.Parse(req.ItemId)
	if err != nil {
		return nil, status.Error(codes.InvalidArgument, "invalid item_id")
	}

	rows, err := sqlcdb.New(s.pool).ListSetProblemsForMistake(ctx, itemID)
	if err != nil {
		return nil, status.Errorf(codes.Internal, "load item problem: %v", err)
	}
	if len(rows) == 0 || rows[0].UserID != uid {
		return nil, status.Error(codes.NotFound, "practice item not found")
	}
	problem := rows[0]
	if problem.VerifyMethod.String == "BANK" || !problem.MistakeID.Valid {
		return s.convertBankItem(ctx, uid, itemID, problem)
	}

	// 源错题：复制 kp_ids 与学科（错题已删时按 FailedPrecondition 拒绝，知识点不能瞎填）
	src, err := s.mistake.GetMistake(ctx, problem.MistakeID.Bytes)
	if err != nil {
		return nil, status.Errorf(codes.FailedPrecondition, "get source mistake: %v", err)
	}
	mk, err := s.mistake.CreateMistake(ctx, &mistakev1.CreateMistakeRequest{
		Id:        uuid.New().String(),
		SubjectId: src.SubjectId,
		Content:   sanitizeContent(problem.Content, true), // 变式题全量内容（含答案/解析）
		Source:    "PRACTICE_VARIANT",
		KpIds:     src.KpIds,
	})
	if err != nil {
		return nil, status.Errorf(codes.Internal, "create mistake: %v", err)
	}
	return &practicev1.ConvertItemToMistakeResponse{MistakeId: mk.Id}, nil
}

// ---- 同步（scope=practice_data）实现在 sync.go，协议见 SYNC_PROTOCOL.md ----

// ================= 辅助 =================

func setToProto(row sqlcdb.PracticeSet) *practicev1.PracticeSet {
	ps := &practicev1.PracticeSet{
		Id:         row.ID.String(),
		Title:      row.Title.String,
		Source:     sourceToProto(row.Source),
		Status:     statusToProto(row.Status),
		TotalCount: int32(row.TotalCount),
		CreatedAt:  timestamppb.New(row.CreatedAt),
		SyncSeq:    row.SyncSeq,
	}
	if row.SubjectID.Valid {
		ps.SubjectId = int32(row.SubjectID.Int16)
	}
	if row.TimeLimitS.Valid {
		ps.TimeLimitS = &row.TimeLimitS.Int32
	}
	if row.Score.Valid {
		v := float64(row.Score.Float32)
		ps.Score = &v
	}
	if row.FinishedAt.Valid {
		ps.FinishedAt = timestamppb.New(row.FinishedAt.Time)
	}
	return ps
}

func sourceToProto(s string) practicev1.PracticeSource {
	switch s {
	case "MANUAL":
		return practicev1.PracticeSource_MANUAL
	case "KP":
		return practicev1.PracticeSource_KP
	case "SMART":
		return practicev1.PracticeSource_SMART
	case "BANK":
		return practicev1.PracticeSource_BANK
	}
	return practicev1.PracticeSource_PRACTICE_SOURCE_UNSPECIFIED
}

func statusToProto(s sqlcdb.PracticeStatus) practicev1.PracticeSetStatus {
	switch s {
	case sqlcdb.PracticeStatusGENERATING:
		return practicev1.PracticeSetStatus_GENERATING
	case sqlcdb.PracticeStatusREADY:
		return practicev1.PracticeSetStatus_READY
	case sqlcdb.PracticeStatusINPROGRESS:
		return practicev1.PracticeSetStatus_IN_PROGRESS
	case sqlcdb.PracticeStatusFINISHED:
		return practicev1.PracticeSetStatus_FINISHED
	case sqlcdb.PracticeStatusFAILED:
		return practicev1.PracticeSetStatus_FAILED
	}
	return practicev1.PracticeSetStatus_PRACTICE_SET_STATUS_UNSPECIFIED
}

func mustJSON(raw []byte) map[string]any {
	var m map[string]any
	_ = json.Unmarshal(raw, &m)
	return m
}
