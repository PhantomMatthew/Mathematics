package server_test

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/org/internal/server"
)

type lifeEnv struct {
	t    *testing.T
	ctx  context.Context
	pool *pgxpool.Pool
	srv  *server.OrgServer
}

func newLifeEnv(t *testing.T, opts ...server.Option) *lifeEnv {
	t.Helper()
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	t.Cleanup(pool.Close)
	return &lifeEnv{t: t, ctx: ctx, pool: pool, srv: server.NewOrgServer(pool, &fakePractice{pool: pool}, fakeMistakes{}, opts...)}
}

func (e *lifeEnv) user(nick string) (uuid.UUID, context.Context) {
	id := uuid.New()
	if _, err := e.pool.Exec(e.ctx, `INSERT INTO users (id, phone, nickname) VALUES ($1, $2, $3)`, id, "8"+id.String()[:10], nick); err != nil {
		e.t.Fatalf("insert user: %v", err)
	}
	return id, auth.ContextWithClaims(e.ctx, &auth.Claims{UserID: id})
}

func (e *lifeEnv) exec(sql string, args ...any) {
	e.t.Helper()
	if _, err := e.pool.Exec(e.ctx, sql, args...); err != nil {
		e.t.Fatalf("%s: %v", sql, err)
	}
}

func (e *lifeEnv) count(sql string, args ...any) int {
	e.t.Helper()
	var n int
	if err := e.pool.QueryRow(e.ctx, sql, args...).Scan(&n); err != nil {
		e.t.Fatalf("%s: %v", sql, err)
	}
	return n
}

// deleteUser 模拟 user-svc DeleteAccount：软删 + 投递 user.deleted。
func (e *lifeEnv) deleteUser(id uuid.UUID, withEvent bool) {
	e.exec(`UPDATE users SET deleted_at = now() WHERE id = $1`, id)
	if withEvent {
		ev, _ := eventbus.NewEvent(eventbus.TopicUserDeleted, map[string]string{"user_id": id.String()})
		if err := e.srv.HandleUserDeleted(e.ctx, ev); err != nil {
			e.t.Fatalf("HandleUserDeleted: %v", err)
		}
	}
}

func (e *lifeEnv) restoreUser(id uuid.UUID, withEvent bool) {
	e.exec(`UPDATE users SET deleted_at = NULL WHERE id = $1`, id)
	if withEvent {
		ev, _ := eventbus.NewEvent(eventbus.TopicUserRestored, map[string]string{"user_id": id.String()})
		if err := e.srv.HandleUserRestored(e.ctx, ev); err != nil {
			e.t.Fatalf("HandleUserRestored: %v", err)
		}
	}
}

func (e *lifeEnv) orgRole(orgID string, uctx context.Context) string {
	e.t.Helper()
	o, err := e.srv.GetOrg(uctx, &orgv1.GetOrgRequest{OrgId: orgID})
	if err != nil {
		return "ERR:" + code(err).String()
	}
	return o.MyRole
}

func (e *lifeEnv) joinTeacher(admin, tctx context.Context, orgID string, joinedAt string) {
	e.t.Helper()
	inv, err := e.srv.CreateInvite(admin, &orgv1.CreateInviteRequest{OrgId: orgID})
	if err != nil {
		e.t.Fatalf("org invite: %v", err)
	}
	if _, err := e.srv.JoinByInvite(tctx, &orgv1.JoinByInviteRequest{Code: inv.Code}); err != nil {
		e.t.Fatalf("teacher join: %v", err)
	}
	if joinedAt != "" {
		uid, _ := auth.UserIDFromContext(tctx)
		e.exec(`UPDATE org_members SET joined_at = now() - $3::interval WHERE org_id = $1 AND user_id = $2`, orgID, uid, joinedAt)
	}
}

// 最小群体：在册学生数 < ORG_MIN_COHORT 只给班级总量；KP 受影响人数不足阈值的知识点被剔除。
func TestMinCohortSmoke(t *testing.T) {
	e := newLifeEnv(t)
	_, actx := e.user("校长")
	org, err := e.srv.CreateOrg(actx, &orgv1.CreateOrgRequest{Name: "cohort"})
	if err != nil {
		t.Fatal(err)
	}
	cls, err := e.srv.CreateClass(actx, &orgv1.CreateClassRequest{OrgId: org.Id, Name: "c"})
	if err != nil {
		t.Fatal(err)
	}
	e.exec(`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`)
	var kpA, kpB int64
	e.exec(`SELECT 1`)
	if err := e.pool.QueryRow(e.ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, 'KP-A', 3) RETURNING id`).Scan(&kpA); err != nil {
		t.Fatal(err)
	}
	if err := e.pool.QueryRow(e.ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, 'KP-B', 3) RETURNING id`).Scan(&kpB); err != nil {
		t.Fatal(err)
	}
	inv, _ := e.srv.CreateInvite(actx, &orgv1.CreateInviteRequest{ClassId: cls.Id})
	add := func(u uuid.UUID, kp int64) {
		id := uuid.New()
		e.exec(`INSERT INTO mistakes (id, user_id, subject_id, content, mastery) VALUES ($1,$2,1,'{}','UNMASTERED')`, id, u)
		e.exec(`INSERT INTO mistake_kps (mistake_id, kp_id, confirmed) VALUES ($1,$2,true)`, id, kp)
	}
	for i := 0; i < 3; i++ {
		u, uctx := e.user("学生")
		if _, err := e.srv.JoinByInvite(uctx, &orgv1.JoinByInviteRequest{Code: inv.Code, Consent: true}); err != nil {
			t.Fatal(err)
		}
		add(u, kpA) // 3 人命中 KP-A
		if i == 0 {
			add(u, kpB) // 仅 1 人命中 KP-B
		}
	}
	stats := func(min int) *orgv1.ClassStats {
		s := server.NewOrgServer(e.pool, nil, nil, server.WithMinCohort(min), server.WithMinTenureDays(0), server.WithStatsRounding(0, 0))
		st, err := s.GetClassStats(actx, &orgv1.GetClassStatsRequest{ClassId: cls.Id})
		if err != nil {
			t.Fatalf("stats(min=%d): %v", min, err)
		}
		return st
	}

	// 3 < 5（缺省）：仅总量
	st := stats(5)
	if !st.Suppressed || st.MinCohort != 5 || len(st.WeakKps) != 0 || st.StudentsReviewed != 0 || st.ReviewParticipationRate != 0 {
		t.Fatalf("small class must be suppressed: %+v", st)
	}
	if st.StudentCount != 3 || st.TotalMistakes != 4 || st.UnmasteredMistakes != 4 || !st.AggregateOnly {
		t.Fatalf("class-level totals must remain: %+v", st)
	}
	// 3 >= 3：不抑制，但仅 1 人命中的 KP-B 被剔除
	st = stats(3)
	if st.Suppressed || len(st.WeakKps) != 1 || st.WeakKps[0].KpId != kpA || st.WeakKps[0].StudentsAffected != 3 {
		t.Fatalf("per-KP threshold: %+v", st)
	}
	// 阈值 1 = 实质关闭
	if st = stats(1); st.Suppressed || len(st.WeakKps) != 2 {
		t.Fatalf("min=1: %+v", st)
	}
	// 缺省值
	def := server.NewOrgServer(e.pool, nil, nil)
	if st, _ := def.GetClassStats(actx, &orgv1.GetClassStatsRequest{ClassId: cls.Id}); !st.Suppressed || st.MinCohort != server.DefaultMinCohort {
		t.Fatalf("default cohort: %+v", st)
	}
}

// 冷静期内：user.deleted 挂起（不可见、可逆）；user.restored 完整恢复；乱序/过期事件与对账兜底。
func TestAccountRestoreSmoke(t *testing.T) {
	e := newLifeEnv(t, server.WithMinCohort(1))
	admin, actx := e.user("校长")
	teacher, tctx := e.user("老师")
	stu, sctx := e.user("学生")
	org, _ := e.srv.CreateOrg(actx, &orgv1.CreateOrgRequest{Name: "restore"})
	e.joinTeacher(actx, tctx, org.Id, "")
	cls, _ := e.srv.CreateClass(tctx, &orgv1.CreateClassRequest{OrgId: org.Id, Name: "c"})
	inv, _ := e.srv.CreateInvite(tctx, &orgv1.CreateInviteRequest{ClassId: cls.Id})
	if _, err := e.srv.JoinByInvite(sctx, &orgv1.JoinByInviteRequest{Code: inv.Code, Consent: true}); err != nil {
		t.Fatal(err)
	}
	e.exec(`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`)
	var kp int64
	if err := e.pool.QueryRow(e.ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, 'KP-R', 3) RETURNING id`).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	a, err := e.srv.CreateAssignment(tctx, &orgv1.CreateAssignmentRequest{ClassId: cls.Id, Title: "t", KpId: kp})
	if err != nil || a.Progress.Assigned != 1 {
		t.Fatalf("assignment: %v %+v", err, a)
	}
	e.exec(`UPDATE practice_sets SET status='FINISHED', score=90 WHERE id = $1`, a.Students[0].PracticeSetId)

	// 删除 → 挂起
	e.deleteUser(stu, true)
	if n := e.count(`SELECT count(*) FROM class_members WHERE user_id=$1 AND suspended_at IS NOT NULL`, stu); n != 1 {
		t.Fatalf("suspended rows: %d", n)
	}
	if ms, _ := e.srv.ListClassMembers(tctx, &orgv1.ListClassMembersRequest{ClassId: cls.Id, Role: "STUDENT"}); len(ms.GetItems()) != 0 {
		t.Fatalf("suspended student visible: %+v", ms)
	}
	if st, _ := e.srv.GetClassStats(tctx, &orgv1.GetClassStatsRequest{ClassId: cls.Id}); st.StudentCount != 0 {
		t.Fatalf("stats still count suspended student: %+v", st)
	}
	ga, _ := e.srv.GetAssignment(tctx, &orgv1.GetAssignmentRequest{AssignmentId: a.Id})
	if len(ga.Students) != 1 || ga.Students[0].UserId != "" || ga.Students[0].HasScore || ga.Students[0].PracticeSetId != "" {
		t.Fatalf("suspended assignment row must be anonymous to teacher: %+v", ga.Students)
	}
	if _, err := e.srv.GetClass(sctx, &orgv1.GetClassRequest{ClassId: cls.Id}); code(err) != codes.NotFound {
		t.Fatalf("suspended user keeps access via live JWT: %v", err)
	}
	// 重复投递幂等；冷静期内 sweeper 不得清除
	ev, _ := eventbus.NewEvent(eventbus.TopicUserDeleted, map[string]string{"user_id": stu.String()})
	_ = e.srv.HandleUserDeleted(e.ctx, ev)
	_ = e.srv.HandleUserDeleted(e.ctx, ev)
	e.srv.SweepOnce(e.ctx)
	if n := e.count(`SELECT count(*) FROM class_members WHERE user_id=$1`, stu); n != 1 {
		t.Fatalf("sweeper must not purge within cooling: %d", n)
	}

	// 恢复 → 完整还原（角色、同意时间、作业成绩）
	e.restoreUser(stu, true)
	ms, _ := e.srv.ListClassMembers(tctx, &orgv1.ListClassMembersRequest{ClassId: cls.Id, Role: "STUDENT"})
	if len(ms.GetItems()) != 1 || ms.Items[0].StatsConsentAt == nil {
		t.Fatalf("restored membership: %+v", ms)
	}
	ga, _ = e.srv.GetAssignment(tctx, &orgv1.GetAssignmentRequest{AssignmentId: a.Id})
	if ga.Students[0].UserId != stu.String() || !ga.Students[0].HasScore || ga.Students[0].Score != 90 {
		t.Fatalf("restored assignment row: %+v", ga.Students)
	}
	if _, err := e.srv.GetClass(sctx, &orgv1.GetClassRequest{ClassId: cls.Id}); err != nil {
		t.Fatalf("restored student access: %v", err)
	}
	// 过期的 user.deleted 事件（账号此时已恢复）不得再次挂起
	ev2, _ := eventbus.NewEvent(eventbus.TopicUserDeleted, map[string]string{"user_id": stu.String()})
	_ = e.srv.HandleUserDeleted(e.ctx, ev2)
	if n := e.count(`SELECT count(*) FROM class_members WHERE user_id=$1 AND suspended_at IS NULL`, stu); n != 1 {
		t.Fatalf("stale delete event re-suspended restored user: %d", n)
	}

	// 事件全丢：sweeper 对账挂起 / 恢复
	e.deleteUser(teacher, false)
	e.srv.SweepOnce(e.ctx)
	if n := e.count(`SELECT count(*) FROM class_members WHERE user_id=$1 AND suspended_at IS NOT NULL`, teacher); n != 1 {
		t.Fatalf("sweeper suspend: %d", n)
	}
	e.restoreUser(teacher, false)
	e.srv.SweepOnce(e.ctx)
	if n := e.count(`SELECT count(*) FROM class_members WHERE user_id=$1 AND suspended_at IS NOT NULL`, teacher) +
		e.count(`SELECT count(*) FROM org_members WHERE user_id=$1 AND suspended_at IS NOT NULL`, teacher); n != 0 {
		t.Fatalf("sweeper restore: %d", n)
	}
	if e.orgRole(org.Id, tctx) != "TEACHER" {
		t.Fatalf("teacher role after restore")
	}

	// 冷静期届满：sweeper 才物理清除；作业行匿名化保留
	e.exec(`UPDATE users SET deleted_at = now() - interval '16 days' WHERE id = $1`, stu)
	e.srv.SweepOnce(e.ctx)
	if n := e.count(`SELECT count(*) FROM class_members WHERE user_id=$1`, stu); n != 0 {
		t.Fatalf("purge after cooling: %d", n)
	}
	if n := e.count(`SELECT count(*) FROM assignment_students WHERE assignment_id=$1 AND user_id IS NULL AND anonymized_at IS NOT NULL`, a.Id); n != 1 {
		t.Fatalf("assignment anonymized after cooling: %d", n)
	}
	_ = admin
}

// 孤儿组织：唯一 ORG_ADMIN 注销 → 晋升任期最长教师；否则归档组织与班级；恢复可逆。
func TestOrphanOrgSmoke(t *testing.T) {
	e := newLifeEnv(t)

	t.Run("promote longest-tenured teacher, restored admin returns as TEACHER", func(t *testing.T) {
		admin, actx := e.user("A")
		t1, t1ctx := e.user("T1")
		t2, t2ctx := e.user("T2")
		org, _ := e.srv.CreateOrg(actx, &orgv1.CreateOrgRequest{Name: "promote"})
		e.joinTeacher(actx, t2ctx, org.Id, "1 day")
		e.joinTeacher(actx, t1ctx, org.Id, "10 days") // T1 任期更长
		e.deleteUser(admin, true)
		if r := e.orgRole(org.Id, t1ctx); r != "ORG_ADMIN" {
			t.Fatalf("T1 should be promoted, got %s", r)
		}
		if r := e.orgRole(org.Id, t2ctx); r != "TEACHER" {
			t.Fatalf("T2 role %s", r)
		}
		if e.orgRole(org.Id, actx) != "ERR:NotFound" {
			t.Fatalf("suspended admin must lose access")
		}
		if o, _ := e.srv.GetOrg(t1ctx, &orgv1.GetOrgRequest{OrgId: org.Id}); o.Archived {
			t.Fatalf("org must stay active")
		}
		// 继任者现在是唯一在任管理员：不能降级/移除自己（挂起的原管理员不计入）
		if _, err := e.srv.UpdateOrgMemberRole(t1ctx, &orgv1.UpdateOrgMemberRoleRequest{OrgId: org.Id, UserId: t1.String(), Role: "TEACHER"}); !hasPrefix(err, "LAST_ADMIN") {
			t.Fatalf("LAST_ADMIN must ignore suspended admins: %v", err)
		}
		if _, err := e.srv.RemoveOrgMember(t1ctx, &orgv1.RemoveOrgMemberRequest{OrgId: org.Id, UserId: t1.String()}); !hasPrefix(err, "LAST_ADMIN") {
			t.Fatalf("remove last active admin: %v", err)
		}
		// 恢复：已交接，原管理员以 TEACHER 回归
		e.restoreUser(admin, true)
		if r := e.orgRole(org.Id, actx); r != "TEACHER" {
			t.Fatalf("restored admin should rejoin as TEACHER, got %s", r)
		}
		if r := e.orgRole(org.Id, t1ctx); r != "ORG_ADMIN" {
			t.Fatalf("successor keeps admin, got %s", r)
		}
		_ = t2
	})

	t.Run("no teacher: archive org and classes, reversible", func(t *testing.T) {
		admin, actx := e.user("A")
		_, sctx := e.user("S")
		org, _ := e.srv.CreateOrg(actx, &orgv1.CreateOrgRequest{Name: "archive"})
		c1, _ := e.srv.CreateClass(actx, &orgv1.CreateClassRequest{OrgId: org.Id, Name: "c1"})
		c2, _ := e.srv.CreateClass(actx, &orgv1.CreateClassRequest{OrgId: org.Id, Name: "c2"})
		if _, err := e.srv.ArchiveClass(actx, &orgv1.ArchiveClassRequest{ClassId: c2.Id}); err != nil { // 手动归档的班级不应被恢复
			t.Fatal(err)
		}
		inv, _ := e.srv.CreateInvite(actx, &orgv1.CreateInviteRequest{ClassId: c1.Id})
		if _, err := e.srv.JoinByInvite(sctx, &orgv1.JoinByInviteRequest{Code: inv.Code, Consent: true}); err != nil {
			t.Fatal(err)
		}
		e.deleteUser(admin, true)
		if n := e.count(`SELECT count(*) FROM orgs WHERE id=$1 AND archived_at IS NOT NULL AND archive_reason='NO_ADMIN'`, org.Id); n != 1 {
			t.Fatalf("org not archived")
		}
		if n := e.count(`SELECT count(*) FROM classes WHERE org_id=$1 AND archived_at IS NOT NULL`, org.Id); n != 2 {
			t.Fatalf("classes archived: %d", n)
		}
		// 学生仍能在 ListMyOrgs 看到只读组织（archived=true）；写操作被拒
		my, _ := e.srv.ListMyOrgs(sctx, &orgv1.ListMyOrgsRequest{})
		if len(my.Items) != 1 || !my.Items[0].Archived {
			t.Fatalf("student org list: %+v", my)
		}
		if _, err := e.srv.CreateInvite(sctx, &orgv1.CreateInviteRequest{OrgId: org.Id}); code(err) == codes.OK {
			t.Fatalf("archived org invite must fail")
		}
		// 新成员不能通过任何仍有效的邀请码加入归档组织
		_, nctx := e.user("N")
		if _, err := e.srv.JoinByInvite(nctx, &orgv1.JoinByInviteRequest{Code: inv.Code, Consent: true}); !hasPrefix(err, "CLASS_ARCHIVED") {
			t.Fatalf("join archived: %v", err)
		}
		// 恢复
		e.restoreUser(admin, true)
		if r := e.orgRole(org.Id, actx); r != "ORG_ADMIN" {
			t.Fatalf("restored role %s", r)
		}
		if n := e.count(`SELECT count(*) FROM orgs WHERE id=$1 AND archived_at IS NULL AND archive_reason IS NULL`, org.Id); n != 1 {
			t.Fatalf("org not unarchived")
		}
		if n := e.count(`SELECT count(*) FROM classes WHERE id=$1 AND archived_at IS NULL`, c1.Id); n != 1 {
			t.Fatalf("c1 not restored")
		}
		if n := e.count(`SELECT count(*) FROM classes WHERE id=$1 AND archived_at IS NOT NULL`, c2.Id); n != 1 {
			t.Fatalf("manually archived class must stay archived")
		}
	})

	t.Run("another admin present: no promotion, no archive", func(t *testing.T) {
		a1, a1ctx := e.user("A1")
		_, a2ctx := e.user("A2")
		_, tctx := e.user("T")
		org, _ := e.srv.CreateOrg(a1ctx, &orgv1.CreateOrgRequest{Name: "two"})
		e.joinTeacher(a1ctx, a2ctx, org.Id, "")
		a2, _ := auth.UserIDFromContext(a2ctx)
		if _, err := e.srv.UpdateOrgMemberRole(a1ctx, &orgv1.UpdateOrgMemberRoleRequest{OrgId: org.Id, UserId: a2.String(), Role: "ORG_ADMIN"}); err != nil {
			t.Fatal(err)
		}
		e.joinTeacher(a1ctx, tctx, org.Id, "")
		e.deleteUser(a1, true)
		if r := e.orgRole(org.Id, tctx); r != "TEACHER" {
			t.Fatalf("no promotion expected, got %s", r)
		}
		if e.count(`SELECT count(*) FROM orgs WHERE id=$1 AND archived_at IS NULL`, org.Id) != 1 {
			t.Fatalf("org must not archive")
		}
		e.restoreUser(a1, true)
		if r := e.orgRole(org.Id, a1ctx); r != "ORG_ADMIN" {
			t.Fatalf("restored admin role %s", r)
		}
	})

	t.Run("purge after cooling keeps orphan handling", func(t *testing.T) {
		admin, actx := e.user("A")
		org, _ := e.srv.CreateOrg(actx, &orgv1.CreateOrgRequest{Name: "purge"})
		e.deleteUser(admin, false)
		e.exec(`UPDATE users SET deleted_at = now() - interval '20 days' WHERE id = $1`, admin)
		e.srv.SweepOnce(e.ctx)
		if e.count(`SELECT count(*) FROM org_members WHERE user_id=$1`, admin) != 0 {
			t.Fatalf("admin row must be purged after cooling")
		}
		if e.count(`SELECT count(*) FROM orgs WHERE id=$1 AND archived_at IS NOT NULL`, org.Id) != 1 {
			t.Fatalf("orphan org must be archived on purge")
		}
	})
}
