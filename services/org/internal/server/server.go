// Package server org-svc gRPC 实现：组织 / 班级 / 成员 RBAC / 邀请码 / 班级聚合统计 / 作业。
//
// 授权模型（ARCHITECTURE.md §12）：成员关系 RBAC，角色存 DB（org_members / class_members），
// 每个 handler 先按调用者 user_id 查成员关系再用 rbac 包决策；JWT 不携带任何角色。
// 非成员访问一律 NOT_FOUND（不泄露资源存在性），成员但角色不足 PERMISSION_DENIED。
package server

import (
	"context"
	"errors"
	"os"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/org/internal/clients"
	"github.com/phantommatthew/mathematics/services/org/internal/rbac"
	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

const (
	maxOrgsPerUser    = 10
	maxClassesPerOrg  = 200
	maxClassStudents  = 200
	maxAssignDispatch = 4 // 派发作业并发调用 practice-svc 的上限
)

const (
	// DefaultMinCohort 班级聚合统计的最小群体（ORG_MIN_COHORT 可调）：在册学生数低于该值不输出可反推个人的分解。
	DefaultMinCohort = 5
	// DefaultCoolingDays 账号注销冷静期（与 user-svc USER_DELETE_COOLING_DAYS 缺省值一致）。
	DefaultCoolingDays = 15
)

type OrgServer struct {
	orgv1.UnimplementedOrgServiceServer
	pool        *pgxpool.Pool
	practice    clients.Practice
	mistakes    clients.Mistakes
	minCohort   int
	coolingDays int

	minTenureDays  int
	rejoinCooldown int
	roundBelow     int
	roundStep      int
	snapshotTTL    time.Duration
	reminders      ReminderQueue // nil = 只靠 DB 扫描兜底（未配置 Redis）
	nudgeCooldown  time.Duration
}

// Option 服务可调参数。
type Option func(*OrgServer)

// WithMinCohort 设置最小群体阈值（<1 按 1 处理，即基本不抑制）。
func WithMinCohort(n int) Option {
	return func(s *OrgServer) {
		if n < 1 {
			n = 1
		}
		s.minCohort = n
	}
}

// WithCoolingDays 设置注销冷静期天数（<=0 = 无冷静期，注销即清除）；必须与 user-svc 保持一致。
func WithCoolingDays(n int) Option { return func(s *OrgServer) { s.coolingDays = n } }

// WithMinTenureDays 入班满 n 天的学生才计入聚合统计（<=0 = 不设门槛）。
func WithMinTenureDays(n int) Option { return func(s *OrgServer) { s.minTenureDays = n } }

// WithRejoinCooldownDays 学生退班/被移出后 n 天内不可重新入班（<=0 = 不设冷却）。
func WithRejoinCooldownDays(n int) Option { return func(s *OrgServer) { s.rejoinCooldown = n } }

// WithStatsRounding 计入人数 < below 时，人数类指标取整到 step 的倍数（step<=1 = 不取整）。
func WithStatsRounding(below, step int) Option {
	return func(s *OrgServer) { s.roundBelow, s.roundStep = below, step }
}

// WithStatsSnapshotTTL 统计快照有效期（<=0 回落到 24h）。
func WithStatsSnapshotTTL(d time.Duration) Option {
	return func(s *OrgServer) {
		if d <= 0 {
			d = DefaultStatsSnapshotTTLHours * time.Hour
		}
		s.snapshotTTL = d
	}
}

// WithReminderQueue 作业提醒延迟队列（pkg/delayqueue）；不配置则仅靠周期 DB 扫描发提醒。
func WithReminderQueue(q ReminderQueue) Option { return func(s *OrgServer) { s.reminders = q } }

// DefaultNudgeCooldownHours 同一作业两次「一键催交」的最小间隔（ORG_NUDGE_COOLDOWN_HOURS 可调）。
const DefaultNudgeCooldownHours = 6

// WithNudgeCooldown 设置催交限流间隔（<=0 按缺省处理）。
func WithNudgeCooldown(d time.Duration) Option {
	return func(s *OrgServer) {
		if d <= 0 {
			d = DefaultNudgeCooldownHours * time.Hour
		}
		s.nudgeCooldown = d
	}
}

// OptionsFromEnv ORG_MIN_COHORT（缺省 5）；冷静期读 ORG_USER_DELETE_COOLING_DAYS，
// 其次 USER_DELETE_COOLING_DAYS（与 user-svc 共用同一取值），缺省 15。
// 防差分：ORG_STATS_MIN_TENURE_DAYS（7）/ ORG_REJOIN_COOLDOWN_DAYS（7）/
// ORG_STATS_ROUND_BELOW（30）/ ORG_STATS_ROUND_STEP（5）/ ORG_STATS_SNAPSHOT_TTL_HOURS（24）；
// 作业催交限流 ORG_NUDGE_COOLDOWN_HOURS（6）。
func OptionsFromEnv() []Option {
	opts := []Option{}
	if v, err := strconv.Atoi(os.Getenv("ORG_MIN_COHORT")); err == nil {
		opts = append(opts, WithMinCohort(v))
	}
	if v, err := strconv.Atoi(os.Getenv("ORG_STATS_MIN_TENURE_DAYS")); err == nil && v >= 0 {
		opts = append(opts, WithMinTenureDays(v))
	}
	if v, err := strconv.Atoi(os.Getenv("ORG_REJOIN_COOLDOWN_DAYS")); err == nil && v >= 0 {
		opts = append(opts, WithRejoinCooldownDays(v))
	}
	below, step := DefaultStatsRoundBelow, DefaultStatsRoundStep
	if v, err := strconv.Atoi(os.Getenv("ORG_STATS_ROUND_BELOW")); err == nil && v >= 0 {
		below = v
	}
	if v, err := strconv.Atoi(os.Getenv("ORG_STATS_ROUND_STEP")); err == nil && v >= 0 {
		step = v
	}
	opts = append(opts, WithStatsRounding(below, step))
	if v, err := strconv.Atoi(os.Getenv("ORG_STATS_SNAPSHOT_TTL_HOURS")); err == nil && v > 0 {
		opts = append(opts, WithStatsSnapshotTTL(time.Duration(v)*time.Hour))
	}
	if v, err := strconv.Atoi(os.Getenv("ORG_NUDGE_COOLDOWN_HOURS")); err == nil && v > 0 {
		opts = append(opts, WithNudgeCooldown(time.Duration(v)*time.Hour))
	}
	for _, k := range []string{"ORG_USER_DELETE_COOLING_DAYS", "USER_DELETE_COOLING_DAYS"} {
		if v, err := strconv.Atoi(os.Getenv(k)); err == nil && v >= 0 {
			opts = append(opts, WithCoolingDays(v))
			break
		}
	}
	return opts
}

// NewOrgServer practice / mistakes 为 nil 时对应功能（作业派发 / 错题明细）返回 Unimplemented。
func NewOrgServer(pool *pgxpool.Pool, practice clients.Practice, mistakes clients.Mistakes, opts ...Option) *OrgServer {
	s := &OrgServer{pool: pool, practice: practice, mistakes: mistakes, minCohort: DefaultMinCohort, coolingDays: DefaultCoolingDays,
		minTenureDays: DefaultMinTenureDays, rejoinCooldown: DefaultRejoinCooldownDays,
		roundBelow: DefaultStatsRoundBelow, roundStep: DefaultStatsRoundStep,
		snapshotTTL: DefaultStatsSnapshotTTLHours * time.Hour, nudgeCooldown: DefaultNudgeCooldownHours * time.Hour}
	for _, o := range opts {
		o(s)
	}
	return s
}

// ---------- 错误与通用辅助 ----------

func errNotFound(msg string) error { return status.Error(codes.NotFound, "NOT_FOUND: "+msg) }
func errForbidden(code, msg string) error {
	return status.Error(codes.PermissionDenied, code+": "+msg)
}
func errBadRequest(msg string) error { return status.Error(codes.InvalidArgument, "BAD_REQUEST: "+msg) }
func errPrecond(code, msg string) error {
	return status.Error(codes.FailedPrecondition, code+": "+msg)
}
func errInternal(what string, err error) error {
	return status.Errorf(codes.Internal, "%s: %v", what, err)
}

// dbErr 把常见约束错误翻译成业务错误，其余按内部错误处理。
func dbErr(what string, err error) error {
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) {
		switch pgErr.Code {
		case "23503": // foreign_key_violation（学科/知识点不存在等）
			return errBadRequest("引用的对象不存在")
		case "23514": // check_violation
			return errBadRequest("参数不合法")
		}
	}
	return errInternal(what, err)
}

func status409(code, msg string) error { return status.Error(codes.AlreadyExists, code+": "+msg) }

func isUniqueViolation(err error) bool {
	var pgErr *pgconn.PgError
	return errors.As(err, &pgErr) && pgErr.Code == "23505"
}

func caller(ctx context.Context) (uuid.UUID, error) { return auth.UserIDFromContext(ctx) }

func parseID(s, field string) (uuid.UUID, error) {
	id, err := uuid.Parse(s)
	if err != nil {
		return uuid.Nil, errBadRequest(field + " 不是合法 UUID")
	}
	return id, nil
}

func cleanName(s, field string) (string, error) {
	s = strings.TrimSpace(s)
	if n := utf8.RuneCountInString(s); n < 1 || n > 100 {
		return "", errBadRequest(field + " 长度需为 1~100 个字符")
	}
	return s, nil
}

func pgUUID(id uuid.UUID) pgtype.UUID { return pgtype.UUID{Bytes: id, Valid: true} }

func pgText(s string) pgtype.Text { return pgtype.Text{String: s, Valid: true} }

// tsPg 可空时间 → proto Timestamp（NULL → nil）。
func tsPg(t pgtype.Timestamptz) *timestamppb.Timestamp {
	if !t.Valid {
		return nil
	}
	return timestamppb.New(t.Time)
}

// ---------- 组织 ----------

func (s *OrgServer) CreateOrg(ctx context.Context, req *orgv1.CreateOrgRequest) (*orgv1.Org, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	name, err := cleanName(req.Name, "name")
	if err != nil {
		return nil, err
	}
	typ := req.OrgType
	if typ == "" {
		typ = "SCHOOL"
	}
	if typ != "SCHOOL" && typ != "INSTITUTION" {
		return nil, errBadRequest("org_type 必须是 SCHOOL/INSTITUTION")
	}
	q := sqlcdb.New(s.pool)
	mine, err := q.ListMyOrgs(ctx, uid)
	if err != nil {
		return nil, errInternal("list orgs", err)
	}
	admins := 0
	for _, o := range mine {
		if o.MyRole == rbac.OrgAdmin {
			admins++
		}
	}
	if admins >= maxOrgsPerUser {
		return nil, errPrecond("ORG_LIMIT", "可创建的组织数已达上限")
	}

	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, errInternal("begin", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)
	org, err := tq.InsertOrg(ctx, sqlcdb.InsertOrgParams{Name: name, OrgType: typ, CreatedBy: uid})
	if err != nil {
		return nil, dbErr("insert org", err)
	}
	if err := tq.UpsertOrgMember(ctx, sqlcdb.UpsertOrgMemberParams{OrgID: org.ID, UserID: uid, Role: rbac.OrgAdmin}); err != nil {
		return nil, dbErr("insert org admin", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, errInternal("commit", err)
	}
	return &orgv1.Org{Id: org.ID.String(), Name: org.Name, OrgType: org.OrgType, MyRole: rbac.OrgAdmin,
		CreatedAt: timestamppb.New(org.CreatedAt)}, nil
}

func (s *OrgServer) ListMyOrgs(ctx context.Context, _ *orgv1.ListMyOrgsRequest) (*orgv1.ListMyOrgsResponse, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	rows, err := sqlcdb.New(s.pool).ListMyOrgs(ctx, uid)
	if err != nil {
		return nil, errInternal("list orgs", err)
	}
	out := &orgv1.ListMyOrgsResponse{Items: make([]*orgv1.Org, 0, len(rows))}
	for _, r := range rows {
		out.Items = append(out.Items, &orgv1.Org{Id: r.ID.String(), Name: r.Name, OrgType: r.OrgType,
			MyRole: r.MyRole, CreatedAt: timestamppb.New(r.CreatedAt), Archived: r.Archived})
	}
	return out, nil
}

// orgActor 取调用者在组织内的角色；非成员 NOT_FOUND。
func (s *OrgServer) orgActor(ctx context.Context, uid, orgID uuid.UUID) (sqlcdb.GetOrgForUserRow, rbac.Actor, error) {
	row, err := sqlcdb.New(s.pool).GetOrgForUser(ctx, sqlcdb.GetOrgForUserParams{ID: orgID, UserID: uid})
	if errors.Is(err, pgx.ErrNoRows) {
		return row, rbac.Actor{}, errNotFound("组织不存在")
	}
	if err != nil {
		return row, rbac.Actor{}, errInternal("get org", err)
	}
	return row, rbac.Actor{OrgRole: row.MyRole}, nil
}

func (s *OrgServer) GetOrg(ctx context.Context, req *orgv1.GetOrgRequest) (*orgv1.Org, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	orgID, err := parseID(req.OrgId, "org_id")
	if err != nil {
		return nil, err
	}
	row, _, err := s.orgActor(ctx, uid, orgID)
	if err != nil {
		return nil, err
	}
	return &orgv1.Org{Id: row.ID.String(), Name: row.Name, OrgType: row.OrgType, MyRole: row.MyRole,
		CreatedAt: timestamppb.New(row.CreatedAt), Archived: row.Archived}, nil
}

func (s *OrgServer) UpdateOrg(ctx context.Context, req *orgv1.UpdateOrgRequest) (*orgv1.Org, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	orgID, err := parseID(req.OrgId, "org_id")
	if err != nil {
		return nil, err
	}
	row, actor, err := s.orgActor(ctx, uid, orgID)
	if err != nil {
		return nil, err
	}
	if !rbac.Allowed(actor, rbac.OrgManage) {
		return nil, errForbidden("FORBIDDEN", "仅组织管理员可修改组织")
	}
	if row.Archived {
		return nil, errPrecond("ORG_ARCHIVED", "组织已归档（只读）")
	}
	name, err := cleanName(req.Name, "name")
	if err != nil {
		return nil, err
	}
	if err := sqlcdb.New(s.pool).UpdateOrgName(ctx, sqlcdb.UpdateOrgNameParams{ID: orgID, Name: name}); err != nil {
		return nil, errInternal("update org", err)
	}
	return &orgv1.Org{Id: row.ID.String(), Name: name, OrgType: row.OrgType, MyRole: row.MyRole,
		CreatedAt: timestamppb.New(row.CreatedAt)}, nil
}

func (s *OrgServer) ListOrgMembers(ctx context.Context, req *orgv1.ListOrgMembersRequest) (*orgv1.ListOrgMembersResponse, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	orgID, err := parseID(req.OrgId, "org_id")
	if err != nil {
		return nil, err
	}
	_, actor, err := s.orgActor(ctx, uid, orgID)
	if err != nil {
		return nil, err
	}
	if !rbac.Allowed(actor, rbac.OrgManage) {
		return nil, errForbidden("FORBIDDEN", "仅组织管理员可查看成员")
	}
	rows, err := sqlcdb.New(s.pool).ListOrgMembers(ctx, orgID)
	if err != nil {
		return nil, errInternal("list org members", err)
	}
	out := &orgv1.ListOrgMembersResponse{Items: make([]*orgv1.OrgMember, 0, len(rows))}
	for _, r := range rows {
		out.Items = append(out.Items, &orgv1.OrgMember{UserId: r.UserID.String(), Nickname: r.Nickname,
			Role: r.Role, JoinedAt: timestamppb.New(r.JoinedAt)})
	}
	return out, nil
}

func (s *OrgServer) UpdateOrgMemberRole(ctx context.Context, req *orgv1.UpdateOrgMemberRoleRequest) (*orgv1.OrgMember, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	orgID, err := parseID(req.OrgId, "org_id")
	if err != nil {
		return nil, err
	}
	target, err := parseID(req.UserId, "user_id")
	if err != nil {
		return nil, err
	}
	_, actor, err := s.orgActor(ctx, uid, orgID)
	if err != nil {
		return nil, err
	}
	if !rbac.Allowed(actor, rbac.OrgManage) {
		return nil, errForbidden("FORBIDDEN", "仅组织管理员可修改成员角色")
	}
	if !rbac.ValidOrgManagedRole(req.Role) {
		return nil, errBadRequest("role 必须是 ORG_ADMIN/TEACHER")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, errInternal("begin", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)
	// 锁组织行，串行化「最后一个管理员」检查
	if _, err := tx.Exec(ctx, `SELECT 1 FROM orgs WHERE id = $1 FOR UPDATE`, orgID); err != nil {
		return nil, errInternal("lock org", err)
	}
	cur, err := tq.GetOrgMemberRole(ctx, sqlcdb.GetOrgMemberRoleParams{OrgID: orgID, UserID: target})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, errNotFound("成员不存在")
	}
	if err != nil {
		return nil, errInternal("get member", err)
	}
	if cur == rbac.OrgAdmin && req.Role != rbac.OrgAdmin {
		n, err := tq.CountOrgAdmins(ctx, orgID)
		if err != nil {
			return nil, errInternal("count admins", err)
		}
		if n <= 1 {
			return nil, errPrecond("LAST_ADMIN", "组织至少需保留一名管理员")
		}
	}
	if err := tq.SetOrgMemberRole(ctx, sqlcdb.SetOrgMemberRoleParams{OrgID: orgID, UserID: target, Role: req.Role}); err != nil {
		return nil, errInternal("set role", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, errInternal("commit", err)
	}
	return &orgv1.OrgMember{UserId: target.String(), Role: req.Role}, nil
}

func (s *OrgServer) RemoveOrgMember(ctx context.Context, req *orgv1.RemoveOrgMemberRequest) (*orgv1.Empty, error) {
	uid, err := caller(ctx)
	if err != nil {
		return nil, err
	}
	orgID, err := parseID(req.OrgId, "org_id")
	if err != nil {
		return nil, err
	}
	target, err := parseID(req.UserId, "user_id")
	if err != nil {
		return nil, err
	}
	_, actor, err := s.orgActor(ctx, uid, orgID)
	if err != nil {
		return nil, err
	}
	self := target == uid
	if !self && !rbac.Allowed(actor, rbac.OrgManage) {
		return nil, errForbidden("FORBIDDEN", "仅组织管理员可移除成员")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return nil, errInternal("begin", err)
	}
	defer tx.Rollback(ctx)
	tq := sqlcdb.New(tx)
	if _, err := tx.Exec(ctx, `SELECT 1 FROM orgs WHERE id = $1 FOR UPDATE`, orgID); err != nil {
		return nil, errInternal("lock org", err)
	}
	cur, err := tq.GetOrgMemberRole(ctx, sqlcdb.GetOrgMemberRoleParams{OrgID: orgID, UserID: target})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, errNotFound("成员不存在")
	}
	if err != nil {
		return nil, errInternal("get member", err)
	}
	if cur == rbac.OrgAdmin {
		n, err := tq.CountOrgAdmins(ctx, orgID)
		if err != nil {
			return nil, errInternal("count admins", err)
		}
		if n <= 1 {
			return nil, errPrecond("LAST_ADMIN", "组织至少需保留一名管理员")
		}
	}
	if err := removeFromOrg(ctx, tq, orgID, target); err != nil {
		return nil, err
	}
	if err := tx.Commit(ctx); err != nil {
		return nil, errInternal("commit", err)
	}
	return &orgv1.Empty{}, nil
}

// removeFromOrg 退出组织 = 退出组织内所有班级（撤销统计共享）+ 作业记录匿名化 + 删组织成员行。
func removeFromOrg(ctx context.Context, tq *sqlcdb.Queries, orgID, user uuid.UUID) error {
	if err := tq.AnonymizeAssignmentsInOrg(ctx, sqlcdb.AnonymizeAssignmentsInOrgParams{OrgID: orgID, UserID: pgUUID(user)}); err != nil {
		return errInternal("anonymize assignments", err)
	}
	if err := tq.RecordOrgClassDepartures(ctx, sqlcdb.RecordOrgClassDeparturesParams{OrgID: orgID, UserID: user}); err != nil {
		return errInternal("record departures", err)
	}
	if err := tq.DeleteClassMembersInOrg(ctx, sqlcdb.DeleteClassMembersInOrgParams{OrgID: orgID, UserID: user}); err != nil {
		return errInternal("delete class members", err)
	}
	if err := tq.DeleteOrgMember(ctx, sqlcdb.DeleteOrgMemberParams{OrgID: orgID, UserID: user}); err != nil {
		return errInternal("delete org member", err)
	}
	return nil
}
