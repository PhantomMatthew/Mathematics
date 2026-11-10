package server_test

// 冒烟测试：真实 Postgres 上的班级闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 覆盖：建组织/班级 → 邀请码（同意 / 过期 / 撤销 / 用尽）→ RBAC 拒绝 → 聚合统计 →
// 错题明细双开关 → 作业派发与进度 → 退班匿名化 → 注销清理。

import (
	"context"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/org/internal/clients"
	"github.com/phantommatthew/mathematics/services/org/internal/server"
)

// fakePractice 直接在 practice_sets 落一行；noSource 名单内的学生模拟「无源错题」。
type fakePractice struct {
	pool     *pgxpool.Pool
	noSource map[uuid.UUID]bool
}

func (f *fakePractice) CreateBankSet(context.Context, uuid.UUID, uuid.UUID, int32, uuid.UUID, *int32) (string, error) {
	return "", status.Error(codes.Unimplemented, "bank practice")
}
func (f *fakePractice) DescribeBankPaper(context.Context, uuid.UUID, uuid.UUID, int32) (*practicev1.DescribeBankPaperResponse, error) {
	return nil, status.Error(codes.Unimplemented, "bank paper")
}
func (f *fakePractice) GetStudentResult(context.Context, uuid.UUID, uuid.UUID) (*practicev1.GetResultResponse, error) {
	return nil, status.Error(codes.Unimplemented, "result")
}
func (f *fakePractice) ReviewAttempt(context.Context, uuid.UUID, uuid.UUID, uuid.UUID, uuid.UUID, float64, string, int32) (*practicev1.ReviewAttemptResponse, error) {
	return nil, status.Error(codes.Unimplemented, "review")
}
func (f *fakePractice) CreateKPSet(ctx context.Context, student uuid.UUID, kpID int64, per int32, tl *int32) (string, error) {
	if f.noSource[student] {
		return "", status.Error(codes.FailedPrecondition, "没有符合条件的错题")
	}
	id := uuid.New()
	_, err := f.pool.Exec(ctx, `INSERT INTO practice_sets (id, user_id, source, subject_id, status, total_count)
		VALUES ($1, $2, 'KP', 1, 'READY', 2)`, id, student)
	return id.String(), err
}

type fakeMistakes struct{}

func (fakeMistakes) ListMistakes(_ context.Context, _ uuid.UUID, _ string, _ int32) (clients.MistakePage, error) {
	return clients.MistakePage{Items: []*mistakev1.Mistake{{
		Id: uuid.NewString(), Content: &commonv1.ProblemContent{StemText: "解方程 x^2=4"}, KpIds: []int64{1},
	}}}, nil
}

func code(err error) codes.Code { return status.Code(err) }

func hasPrefix(err error, p string) bool { return err != nil && strings.Contains(err.Error(), p+":") }

func TestOrgSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	newUser := func(nick string) (uuid.UUID, context.Context) {
		id := uuid.New()
		if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone, nickname) VALUES ($1, $2, $3)`, id, "9"+id.String()[:10], nick); err != nil {
			t.Fatalf("insert user: %v", err)
		}
		return id, auth.ContextWithClaims(ctx, &auth.Claims{UserID: id})
	}
	admin, actx := newUser("校长")
	_, tctx := newUser("王老师")
	s1, s1ctx := newUser("学生甲")
	s2, s2ctx := newUser("学生乙")
	s3, s3ctx := newUser("学生丙")
	_, octx := newUser("路人")

	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	var kp int64
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, '一元二次方程', 3) RETURNING id`).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	// 学生甲有 2 道错题（含 1 道已掌握），学生乙 1 道，丙没有
	addMistake := func(u uuid.UUID, mastery string) {
		id := uuid.New()
		if _, err := pool.Exec(ctx, `INSERT INTO mistakes (id, user_id, subject_id, content, mastery) VALUES ($1,$2,1,'{"stem_text":"秘密题干"}',$3)`, id, u, mastery); err != nil {
			t.Fatal(err)
		}
		if _, err := pool.Exec(ctx, `INSERT INTO mistake_kps (mistake_id, kp_id, confirmed) VALUES ($1,$2,true)`, id, kp); err != nil {
			t.Fatal(err)
		}
	}
	addMistake(s1, "UNMASTERED")
	addMistake(s1, "MASTERED")
	addMistake(s2, "UNMASTERED")

	srv := server.NewOrgServer(pool, &fakePractice{pool: pool, noSource: map[uuid.UUID]bool{s3: true}}, fakeMistakes{}, server.WithMinCohort(2), server.WithMinTenureDays(0), server.WithStatsRounding(0, 0))

	// ---- 组织 / 班级 ----
	org, err := srv.CreateOrg(actx, &orgv1.CreateOrgRequest{Name: "实验中学"})
	if err != nil || org.MyRole != "ORG_ADMIN" {
		t.Fatalf("CreateOrg: %v %+v", err, org)
	}
	if _, err := srv.CreateClass(s1ctx, &orgv1.CreateClassRequest{OrgId: org.Id, Name: "x"}); code(err) != codes.NotFound {
		t.Fatalf("non-member CreateClass should be NOT_FOUND, got %v", err)
	}
	// 教师经组织级邀请入组织
	oinv, err := srv.CreateInvite(actx, &orgv1.CreateInviteRequest{OrgId: org.Id})
	if err != nil || oinv.Role != "TEACHER" || oinv.ClassId != "" {
		t.Fatalf("org invite: %v %+v", err, oinv)
	}
	if _, err := srv.JoinByInvite(tctx, &orgv1.JoinByInviteRequest{Code: strings.ToLower(oinv.Code)}); err != nil {
		t.Fatalf("teacher join org: %v", err)
	}
	if _, err := srv.JoinByInvite(tctx, &orgv1.JoinByInviteRequest{Code: oinv.Code}); !hasPrefix(err, "ALREADY_MEMBER") {
		t.Fatalf("re-join: %v", err)
	}
	cls, err := srv.CreateClass(tctx, &orgv1.CreateClassRequest{OrgId: org.Id, Name: "初三(1)班", Grade: 9})
	if err != nil || cls.MyRole != "TEACHER" {
		t.Fatalf("CreateClass: %v %+v", err, cls)
	}
	if _, err := srv.ListOrgMembers(tctx, &orgv1.ListOrgMembersRequest{OrgId: org.Id}); code(err) != codes.PermissionDenied {
		t.Fatalf("teacher must not list org members: %v", err)
	}

	// ---- 邀请码生命周期 ----
	inv, err := srv.CreateInvite(tctx, &orgv1.CreateInviteRequest{ClassId: cls.Id, MaxUses: 3})
	if err != nil || inv.Status != "ACTIVE" || inv.Role != "STUDENT" {
		t.Fatalf("CreateInvite: %v %+v", err, inv)
	}
	if _, err := srv.CreateInvite(tctx, &orgv1.CreateInviteRequest{ClassId: cls.Id, Role: "TEACHER"}); code(err) != codes.PermissionDenied {
		t.Fatalf("class teacher must not mint teacher invites: %v", err)
	}
	pv, err := srv.PreviewInvite(s1ctx, &orgv1.PreviewInviteRequest{Code: inv.Code})
	if err != nil || !pv.RequiresConsent || pv.ClassName != "初三(1)班" || len(pv.SharedWithTeacher) == 0 || pv.AlreadyMember {
		t.Fatalf("preview: %v %+v", err, pv)
	}
	if _, err := srv.JoinByInvite(s1ctx, &orgv1.JoinByInviteRequest{Code: inv.Code}); !hasPrefix(err, "CONSENT_REQUIRED") {
		t.Fatalf("join without consent: %v", err)
	}
	for _, c := range []context.Context{s1ctx, s2ctx} {
		if _, err := srv.JoinByInvite(c, &orgv1.JoinByInviteRequest{Code: inv.Code, Consent: true}); err != nil {
			t.Fatalf("student join: %v", err)
		}
	}
	if _, err := srv.JoinByInvite(s3ctx, &orgv1.JoinByInviteRequest{Code: "NOPE0000", Consent: true}); !hasPrefix(err, "INVITE_NOT_FOUND") {
		t.Fatalf("unknown code: %v", err)
	}
	// 过期
	if _, err := pool.Exec(ctx, `UPDATE invite_codes SET expires_at = now() - interval '1 minute' WHERE id = $1`, inv.Id); err != nil {
		t.Fatal(err)
	}
	if _, err := srv.JoinByInvite(s3ctx, &orgv1.JoinByInviteRequest{Code: inv.Code, Consent: true}); !hasPrefix(err, "INVITE_EXPIRED") {
		t.Fatalf("expired: %v", err)
	}
	// 撤销优先于过期
	if _, err := srv.RevokeInvite(s1ctx, &orgv1.RevokeInviteRequest{InviteId: inv.Id}); code(err) != codes.PermissionDenied && code(err) != codes.NotFound {
		t.Fatalf("student revoke must fail: %v", err)
	}
	if r, err := srv.RevokeInvite(tctx, &orgv1.RevokeInviteRequest{InviteId: inv.Id}); err != nil || r.Status != "REVOKED" {
		t.Fatalf("revoke: %v %+v", err, r)
	}
	if _, err := srv.JoinByInvite(s3ctx, &orgv1.JoinByInviteRequest{Code: inv.Code, Consent: true}); !hasPrefix(err, "INVITE_REVOKED") {
		t.Fatalf("revoked: %v", err)
	}
	// 用尽 / 正常入班（学生丙）
	one, _ := srv.CreateInvite(tctx, &orgv1.CreateInviteRequest{ClassId: cls.Id, MaxUses: 1})
	if _, err := srv.JoinByInvite(s3ctx, &orgv1.JoinByInviteRequest{Code: one.Code, Consent: true}); err != nil {
		t.Fatalf("s3 join: %v", err)
	}
	if _, err := srv.JoinByInvite(octx, &orgv1.JoinByInviteRequest{Code: one.Code, Consent: true}); !hasPrefix(err, "INVITE_EXHAUSTED") {
		t.Fatalf("exhausted: %v", err)
	}

	// ---- RBAC：学生与路人 ----
	if _, err := srv.ListClassMembers(s1ctx, &orgv1.ListClassMembersRequest{ClassId: cls.Id}); code(err) != codes.PermissionDenied {
		t.Fatalf("student list members: %v", err)
	}
	if _, err := srv.GetClassStats(s1ctx, &orgv1.GetClassStatsRequest{ClassId: cls.Id}); code(err) != codes.PermissionDenied {
		t.Fatalf("student stats: %v", err)
	}
	if _, err := srv.GetClass(octx, &orgv1.GetClassRequest{ClassId: cls.Id}); code(err) != codes.NotFound {
		t.Fatalf("outsider GetClass: %v", err)
	}
	if _, err := srv.GetClassStats(octx, &orgv1.GetClassStatsRequest{ClassId: cls.Id}); code(err) != codes.NotFound {
		t.Fatalf("outsider stats: %v", err)
	}
	gc, err := srv.GetClass(s1ctx, &orgv1.GetClassRequest{ClassId: cls.Id})
	if err != nil || gc.StudentCount != 0 {
		t.Fatalf("student view must hide counts: %v %+v", err, gc)
	}
	ms, err := srv.ListClassMembers(tctx, &orgv1.ListClassMembersRequest{ClassId: cls.Id})
	if err != nil || len(ms.Items) != 4 {
		t.Fatalf("teacher members: %v %d", err, len(ms.GetItems()))
	}
	for _, m := range ms.Items {
		if m.Role == "STUDENT" && m.StatsConsentAt == nil {
			t.Fatalf("student %s missing consent timestamp", m.UserId)
		}
	}
	// 管理员无需入班即可看班
	if _, err := srv.GetClass(actx, &orgv1.GetClassRequest{ClassId: cls.Id}); err != nil {
		t.Fatalf("admin GetClass: %v", err)
	}

	// ---- 聚合统计 ----
	st, err := srv.GetClassStats(tctx, &orgv1.GetClassStatsRequest{ClassId: cls.Id})
	if err != nil {
		t.Fatalf("stats: %v", err)
	}
	if !st.AggregateOnly || st.StudentCount != 3 || st.TotalMistakes != 3 || st.UnmasteredMistakes != 2 || st.NewMistakes != 3 {
		t.Fatalf("stats: %+v", st)
	}
	if len(st.WeakKps) != 1 || st.WeakKps[0].KpId != kp || st.WeakKps[0].StudentsAffected != 2 {
		t.Fatalf("weak kps: %+v", st.WeakKps)
	}

	// ---- 错题明细：班级开关 + 学生同意 ----
	if _, err := srv.ListMemberMistakes(tctx, &orgv1.ListMemberMistakesRequest{ClassId: cls.Id, UserId: s1.String()}); !hasPrefix(err, "MISTAKE_DETAIL_DISABLED") {
		t.Fatalf("detail default off: %v", err)
	}
	on := true
	if _, err := srv.UpdateClass(tctx, &orgv1.UpdateClassRequest{ClassId: cls.Id, AllowMistakeDetail: &on}); err != nil {
		t.Fatal(err)
	}
	if _, err := srv.ListMemberMistakes(tctx, &orgv1.ListMemberMistakesRequest{ClassId: cls.Id, UserId: s1.String()}); !hasPrefix(err, "MISTAKE_DETAIL_NOT_CONSENTED") {
		t.Fatalf("needs student consent: %v", err)
	}
	if _, err := srv.SetMyDetailConsent(tctx, &orgv1.SetMyDetailConsentRequest{ClassId: cls.Id, ShareMistakeDetail: true}); code(err) != codes.PermissionDenied {
		t.Fatalf("teacher cannot consent on behalf: %v", err)
	}
	if _, err := srv.SetMyDetailConsent(s1ctx, &orgv1.SetMyDetailConsentRequest{ClassId: cls.Id, ShareMistakeDetail: true}); err != nil {
		t.Fatal(err)
	}
	if mm, err := srv.ListMemberMistakes(tctx, &orgv1.ListMemberMistakesRequest{ClassId: cls.Id, UserId: s1.String()}); err != nil || len(mm.Items) != 1 || mm.Items[0].StemText == "" {
		t.Fatalf("detail: %v %+v", err, mm)
	}
	// 学生读取自己的开关/同意时间（members 接口对学生仍 403）；其他同学不受影响；非成员为零值
	if g, err := srv.GetClass(s1ctx, &orgv1.GetClassRequest{ClassId: cls.Id}); err != nil || !g.MyShareMistakeDetail || g.MyStatsConsentAt == nil {
		t.Fatalf("my consent fields (get): %v %+v", err, g)
	}
	if g, _ := srv.GetClass(s2ctx, &orgv1.GetClassRequest{ClassId: cls.Id}); g.MyShareMistakeDetail || g.MyStatsConsentAt == nil {
		t.Fatalf("s2 fields: %+v", g)
	}
	if l, err := srv.ListMyClasses(s1ctx, &orgv1.ListMyClassesRequest{}); err != nil || len(l.Items) != 1 || !l.Items[0].MyShareMistakeDetail || l.Items[0].MyStatsConsentAt == nil {
		t.Fatalf("my consent fields (list): %v %+v", err, l)
	}
	if g, err := srv.GetClass(actx, &orgv1.GetClassRequest{ClassId: cls.Id}); err != nil || g.MyRole != "" || g.MyShareMistakeDetail || g.MyStatsConsentAt != nil {
		t.Fatalf("org admin non-member: %v %+v", err, g)
	}
	if _, err := srv.ListMemberMistakes(s1ctx, &orgv1.ListMemberMistakesRequest{ClassId: cls.Id, UserId: s1.String()}); code(err) != codes.PermissionDenied {
		t.Fatalf("student cannot use teacher detail API: %v", err)
	}

	// ---- 作业 ----
	if _, err := srv.CreateAssignment(s1ctx, &orgv1.CreateAssignmentRequest{ClassId: cls.Id, Title: "x", KpId: kp}); code(err) != codes.PermissionDenied {
		t.Fatalf("student create assignment: %v", err)
	}
	if _, err := srv.CreateAssignment(tctx, &orgv1.CreateAssignmentRequest{ClassId: cls.Id, Title: "x", KpId: 99999999}); code(err) != codes.InvalidArgument {
		t.Fatalf("unknown kp: %v", err)
	}
	a, err := srv.CreateAssignment(tctx, &orgv1.CreateAssignmentRequest{ClassId: cls.Id, Title: "二次方程巩固", KpId: kp})
	if err != nil {
		t.Fatalf("CreateAssignment: %v", err)
	}
	if a.Progress.Total != 3 || a.Progress.Assigned != 2 || a.Progress.Failed != 1 {
		t.Fatalf("progress: %+v", a.Progress)
	}
	for _, st := range a.Students {
		if st.UserId == s3.String() && st.FailCode != "NO_SOURCE_MISTAKES" {
			t.Fatalf("s3 fail code: %+v", st)
		}
	}
	// 学生乙完成练习，得分回流
	var setID uuid.UUID
	for _, st := range a.Students {
		if st.UserId == s2.String() {
			setID = uuid.MustParse(st.PracticeSetId)
		}
	}
	if _, err := pool.Exec(ctx, `UPDATE practice_sets SET status='FINISHED', score=80, finished_at=now() WHERE id=$1`, setID); err != nil {
		t.Fatal(err)
	}
	a2, err := srv.GetAssignment(tctx, &orgv1.GetAssignmentRequest{AssignmentId: a.Id})
	if err != nil || a2.Progress.Finished != 1 || a2.Progress.Scored != 1 || a2.Progress.AvgScore != 80 {
		t.Fatalf("progress after finish: %v %+v", err, a2.GetProgress())
	}
	// 学生只能看到自己的一行
	mine, err := srv.GetAssignment(s2ctx, &orgv1.GetAssignmentRequest{AssignmentId: a.Id})
	if err != nil || len(mine.Students) != 1 || mine.Students[0].UserId != s2.String() || mine.Progress != nil {
		t.Fatalf("student view: %v %+v", err, mine)
	}
	if _, err := srv.GetAssignment(octx, &orgv1.GetAssignmentRequest{AssignmentId: a.Id}); code(err) != codes.NotFound {
		t.Fatalf("outsider assignment: %v", err)
	}
	if my, err := srv.ListMyAssignments(s2ctx, &orgv1.ListMyAssignmentsRequest{}); err != nil || len(my.Items) != 1 || my.Items[0].Students[0].Score != 80 {
		t.Fatalf("ListMyAssignments: %v %+v", err, my)
	}
	// 丙补了错题后重新派发
	addMistake(s3, "UNMASTERED")
	srv2 := server.NewOrgServer(pool, &fakePractice{pool: pool}, fakeMistakes{}, server.WithMinCohort(2))
	ra, err := srv2.RedispatchAssignment(tctx, &orgv1.RedispatchAssignmentRequest{AssignmentId: a.Id})
	if err != nil || ra.Progress.Failed != 0 || ra.Progress.Assigned != 3 {
		t.Fatalf("redispatch: %v %+v", err, ra.GetProgress())
	}

	// ---- 退班：撤销共享 + 匿名化 ----
	if _, err := srv.LeaveClass(s2ctx, &orgv1.LeaveClassRequest{ClassId: cls.Id}); err != nil {
		t.Fatalf("leave: %v", err)
	}
	if _, err := srv.GetClass(s2ctx, &orgv1.GetClassRequest{ClassId: cls.Id}); code(err) != codes.NotFound {
		t.Fatalf("left member should lose access: %v", err)
	}
	a3, _ := srv.GetAssignment(tctx, &orgv1.GetAssignmentRequest{AssignmentId: a.Id})
	anon := 0
	for _, st := range a3.Students {
		if st.UserId == "" {
			anon++
			if st.PracticeSetId != "" || st.HasScore {
				t.Fatalf("anonymized row leaks: %+v", st)
			}
		}
	}
	if anon != 1 || a3.Progress.Total != 3 {
		t.Fatalf("anonymized rows=%d progress=%+v", anon, a3.Progress)
	}
	// 统计按日冻结：退班后快照未过期仍是旧值；快照过期重算后才排除已退班学生
	if frozen, _ := srv.GetClassStats(tctx, &orgv1.GetClassStatsRequest{ClassId: cls.Id}); frozen.StudentCount != 3 {
		t.Fatalf("snapshot must stay frozen until it expires: %+v", frozen)
	}
	if _, err := pool.Exec(ctx, `UPDATE class_stats_snapshots SET snapshot_at = now() - interval '2 days'`); err != nil {
		t.Fatal(err)
	}
	st2, _ := srv.GetClassStats(tctx, &orgv1.GetClassStatsRequest{ClassId: cls.Id})
	if st2.StudentCount != 2 {
		t.Fatalf("stats after leave: %+v", st2)
	}

	// ---- 账号注销：事件处理 + 幂等 + 清理 ----
	if _, err := pool.Exec(ctx, `UPDATE users SET deleted_at = now() WHERE id = $1`, s1); err != nil {
		t.Fatal(err)
	}
	ev, _ := eventbus.NewEvent(eventbus.TopicUserDeleted, map[string]string{"user_id": s1.String()})
	for i := 0; i < 2; i++ {
		if err := srv.HandleUserDeleted(ctx, ev); err != nil {
			t.Fatalf("HandleUserDeleted #%d: %v", i, err)
		}
	}
	var n int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM class_members WHERE user_id = $1 AND suspended_at IS NOT NULL`, s1).Scan(&n); err != nil || n != 1 {
		t.Fatalf("memberships should be suspended (reversible) after delete: %d %v", n, err)
	}
	// 冷静期内：学生丙/乙不受影响，老师视角看不到学生甲（成员列表与统计均排除）
	if ml, _ := srv.ListClassMembers(tctx, &orgv1.ListClassMembersRequest{ClassId: cls.Id, Role: "STUDENT"}); len(ml.GetItems()) != 1 {
		t.Fatalf("suspended member must be hidden: %+v", ml)
	}
	// 内部补偿 RPC：强制不可逆清除，且幂等
	for i := 0; i < 2; i++ {
		if _, err := srv.PurgeUserMemberships(ctx, &orgv1.PurgeUserMembershipsRequest{UserId: s1.String()}); err != nil {
			t.Fatal(err)
		}
	}
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM class_members WHERE user_id = $1`, s1).Scan(&n); err != nil || n != 0 {
		t.Fatalf("memberships after purge: %d %v", n, err)
	}
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM assignment_students WHERE user_id = $1`, s1).Scan(&n); err != nil || n != 0 {
		t.Fatalf("assignment rows after purge: %d %v", n, err)
	}

	// ---- 归档后只读 + 管理员角色保护 ----
	if _, err := srv.ArchiveClass(tctx, &orgv1.ArchiveClassRequest{ClassId: cls.Id}); err != nil {
		t.Fatal(err)
	}
	if _, err := srv.CreateInvite(tctx, &orgv1.CreateInviteRequest{ClassId: cls.Id}); !hasPrefix(err, "CLASS_ARCHIVED") {
		t.Fatalf("archived invite: %v", err)
	}
	if _, err := srv.UpdateOrgMemberRole(actx, &orgv1.UpdateOrgMemberRoleRequest{OrgId: org.Id, UserId: admin.String(), Role: "TEACHER"}); !hasPrefix(err, "LAST_ADMIN") {
		t.Fatalf("last admin demotion: %v", err)
	}
}
