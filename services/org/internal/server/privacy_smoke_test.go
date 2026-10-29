package server_test

import (
	"context"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/protobuf/types/known/timestamppb"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/delayqueue"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/org/internal/server"
)

type pushed struct {
	member string
	at     time.Time
}

type fakeQueue struct {
	mu   sync.Mutex
	adds []pushed
}

func (q *fakeQueue) Push(_ context.Context, m string, at time.Time, _ []byte) error {
	q.mu.Lock()
	defer q.mu.Unlock()
	q.adds = append(q.adds, pushed{m, at})
	return nil
}
func (q *fakeQueue) PopDue(context.Context, time.Time, int) ([]delayqueue.Message, error) {
	return nil, nil
}

// 一个班 + 教师；返回邀请码。
func (e *lifeEnv) classWithTeacher() (orgID, classID, inviteCode string, actx context.Context) {
	_, actx = e.user("校长")
	org, err := e.srv.CreateOrg(actx, &orgv1.CreateOrgRequest{Name: "priv-" + uuid.NewString()[:6]})
	if err != nil {
		e.t.Fatal(err)
	}
	cls, err := e.srv.CreateClass(actx, &orgv1.CreateClassRequest{OrgId: org.Id, Name: "c"})
	if err != nil {
		e.t.Fatal(err)
	}
	inv, err := e.srv.CreateInvite(actx, &orgv1.CreateInviteRequest{ClassId: cls.Id})
	if err != nil {
		e.t.Fatal(err)
	}
	return org.Id, cls.Id, inv.Code, actx
}

func (e *lifeEnv) join(invCode string, nick string) (uuid.UUID, context.Context) {
	e.t.Helper()
	u, uctx := e.user(nick)
	if _, err := e.srv.JoinByInvite(uctx, &orgv1.JoinByInviteRequest{Code: invCode, Consent: true}); err != nil {
		e.t.Fatalf("join: %v", err)
	}
	return u, uctx
}

func TestStatsTenureSnapshotRoundingSmoke(t *testing.T) {
	e := newLifeEnv(t)
	_, classID, invCode, actx := e.classWithTeacher()
	e.exec(`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`)
	var kp int64
	if err := e.pool.QueryRow(e.ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, 'KP-P', 3) RETURNING id`).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	var ids []uuid.UUID
	for i := 0; i < 7; i++ {
		u, _ := e.join(invCode, "学生")
		ids = append(ids, u)
		if i < 6 { // 前 6 人命中 KP
			m := uuid.New()
			e.exec(`INSERT INTO mistakes (id, user_id, subject_id, content, mastery) VALUES ($1,$2,1,'{}','UNMASTERED')`, m, u)
			e.exec(`INSERT INTO mistake_kps (mistake_id, kp_id, confirmed) VALUES ($1,$2,true)`, m, kp)
		}
	}
	get := func() *orgv1.ClassStats {
		st, err := e.srv.GetClassStats(actx, &orgv1.GetClassStatsRequest{ClassId: classID})
		if err != nil {
			t.Fatal(err)
		}
		return st
	}
	// 全部刚入班：任期不足，不计入
	st := get()
	if st.StudentCount != 0 || !st.Suppressed || st.TotalMistakes != 0 || st.MinTenureDays != 7 || st.SnapshotAt == nil {
		t.Fatalf("new joiners must not count: %+v", st)
	}
	// 6 人满任期，1 人（ids[6]）仍是新人；快照未过期时仍冻结为旧值
	e.exec(`UPDATE class_members SET joined_at = now() - interval '8 days' WHERE class_id = $1 AND user_id = ANY($2)`, classID, ids[:6])
	if frozen := get(); frozen.StudentCount != 0 || !frozen.SnapshotAt.AsTime().Equal(st.SnapshotAt.AsTime()) {
		t.Fatalf("snapshot must be frozen within TTL: %+v", frozen)
	}
	e.exec(`UPDATE class_stats_snapshots SET snapshot_at = now() - interval '2 days'`)
	st = get()
	if st.StudentCount != 6 || st.Suppressed || !st.CountsRounded || st.RoundingStep != 5 {
		t.Fatalf("after expiry: %+v", st)
	}
	// 6 人命中 → 就近取整到 5；参与率不超过 1
	if len(st.WeakKps) != 1 || st.WeakKps[0].StudentsAffected != 5 || st.ReviewParticipationRate > 1 {
		t.Fatalf("rounded kp counts: %+v", st)
	}
	// 小众 KP：仅 2 人命中（取整 0）且低于 min cohort → 不出现
	if st.StudentsReviewed != 0 {
		t.Fatalf("students_reviewed: %+v", st)
	}
	// 同一冻结快照：中途退班不会立刻改变已发布数字
	first := get().SnapshotAt.AsTime()
	if _, err := e.srv.LeaveClass(mustCtx(e, ids[0]), &orgv1.LeaveClassRequest{ClassId: classID}); err != nil {
		t.Fatal(err)
	}
	if got := get(); got.StudentCount != 6 {
		t.Fatalf("leave must not change the frozen snapshot: %+v", got)
	}
	if !get().SnapshotAt.AsTime().Equal(first) {
		t.Fatal("snapshot changed without expiry")
	}
}

func TestRejoinCooldownSmoke(t *testing.T) {
	e := newLifeEnv(t)
	_, classID, invCode, actx := e.classWithTeacher()
	u, uctx := e.join(invCode, "学生")
	if _, err := e.srv.LeaveClass(uctx, &orgv1.LeaveClassRequest{ClassId: classID}); err != nil {
		t.Fatal(err)
	}
	_, err := e.srv.JoinByInvite(uctx, &orgv1.JoinByInviteRequest{Code: invCode, Consent: true})
	if code(err) != codes.AlreadyExists || !strings.Contains(err.Error(), "REJOIN_COOLDOWN") || !strings.Contains(err.Error(), "retry_after_s=") {
		t.Fatalf("rejoin must hit cooldown: %v", err)
	}
	// 教师移出同样进冷却
	_, u2ctx := e.join(invCode, "学生2")
	u2, _ := auth.UserIDFromContext(u2ctx)
	if _, err := e.srv.RemoveClassMember(actx, &orgv1.RemoveClassMemberRequest{ClassId: classID, UserId: u2.String()}); err != nil {
		t.Fatal(err)
	}
	if _, err := e.srv.JoinByInvite(u2ctx, &orgv1.JoinByInviteRequest{Code: invCode, Consent: true}); !strings.Contains(errStr(err), "REJOIN_COOLDOWN") {
		t.Fatalf("teacher removal must not bypass cooldown: %v", err)
	}
	// 冷却期满后可重新加入
	e.exec(`UPDATE class_departures SET left_at = now() - interval '8 days' WHERE user_id = $1`, u)
	if _, err := e.srv.JoinByInvite(uctx, &orgv1.JoinByInviteRequest{Code: invCode, Consent: true}); err != nil {
		t.Fatalf("rejoin after cooldown: %v", err)
	}
	// 冷却关闭（0 天）：立即可重新加入
	off := newLifeEnv(t, server.WithRejoinCooldownDays(0))
	_, cid2, invCode2, _ := off.classWithTeacher()
	_, c2 := off.join(invCode2, "学生")
	if _, err := off.srv.LeaveClass(c2, &orgv1.LeaveClassRequest{ClassId: cid2}); err != nil {
		t.Fatal(err)
	}
	if _, err := off.srv.JoinByInvite(c2, &orgv1.JoinByInviteRequest{Code: invCode2, Consent: true}); err != nil {
		t.Fatalf("cooldown disabled: %v", err)
	}
}

func TestAssignmentRemindersSmoke(t *testing.T) {
	q := &fakeQueue{}
	e := newLifeEnv(t, server.WithReminderQueue(q))
	_, classID, invCode, actx := e.classWithTeacher()
	s1, _ := e.join(invCode, "甲")
	s2, _ := e.join(invCode, "乙")
	e.exec(`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`)
	var kp int64
	if err := e.pool.QueryRow(e.ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, 'KP-R', 3) RETURNING id`).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	due := time.Now().Add(72 * time.Hour)
	a, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "二次方程", KpId: kp, DueAt: tsOf(due)})
	if err != nil {
		t.Fatal(err)
	}
	events := func(topic string) int {
		return e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2`, topic, a.Id)
	}
	if n := events(eventbus.TopicAssignmentAssigned); n != 2 {
		t.Fatalf("assigned events=%d want 2", n)
	}
	// 重新派发不重复推送
	if _, err := e.srv.RedispatchAssignment(actx, &orgv1.RedispatchAssignmentRequest{AssignmentId: a.Id}); err != nil {
		t.Fatal(err)
	}
	if n := events(eventbus.TopicAssignmentAssigned); n != 2 {
		t.Fatalf("redispatch duplicated pushes: %d", n)
	}
	// 排了 2 条 due-soon（默认偏移 24h）+ 1 条汇总（due）
	var soon, sum int
	for _, p := range q.adds {
		switch {
		case strings.HasPrefix(p.member, "due:") && absDur(p.at.Sub(due.Add(-24*time.Hour))) < time.Second:
			soon++
		case strings.HasPrefix(p.member, "sum:"):
			sum++
		}
	}
	if soon < 2 || sum < 1 {
		t.Fatalf("scheduled: %+v", q.adds)
	}
	// 事件载荷：只含收件人自己的 practice_set，不含其他学生信息
	var payload string
	if err := e.pool.QueryRow(e.ctx, `SELECT payload::text FROM outbox_events WHERE event_type = $1 AND message_key = $2 AND payload->>'assignment_id' = $3`,
		eventbus.TopicAssignmentAssigned, s1.String(), a.Id).Scan(&payload); err != nil || strings.Contains(payload, s2.String()) {
		t.Fatalf("payload leak or missing: %v %s", err, payload)
	}

	// 进入 24h 窗口：DB 扫描兜底；s2 已完成 → 不提醒；重复扫描幂等
	e.exec(`UPDATE assignments SET due_at = now() + interval '12 hours', reminders_set_at = now() - interval '3 days' WHERE id = $1`, a.Id)
	e.exec(`UPDATE assignment_students SET created_at = now() - interval '3 days' WHERE assignment_id = $1`, a.Id)
	e.exec(`UPDATE practice_sets SET status = 'FINISHED' WHERE id = (SELECT practice_set_id FROM assignment_students WHERE assignment_id = $1 AND user_id = $2)`, a.Id, s2)
	e.srv.SweepRemindersOnce(e.ctx)
	e.srv.SweepRemindersOnce(e.ctx)
	if n := events(eventbus.TopicAssignmentDueSoon); n != 1 {
		t.Fatalf("due-soon events=%d want 1 (s2 finished)", n)
	}
	if n := e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND message_key = $2`, eventbus.TopicAssignmentDueSoon, s2.String()); n != 0 {
		t.Fatalf("finished student must not be reminded")
	}

	// 截止后：教师汇总一次，1/2 人完成；仅聚合计数
	e.exec(`UPDATE assignments SET due_at = now() - interval '1 hour' WHERE id = $1`, a.Id)
	e.srv.SweepRemindersOnce(e.ctx)
	e.srv.SweepRemindersOnce(e.ctx)
	if n := events(eventbus.TopicAssignmentDueSummary); n != 1 {
		t.Fatalf("summary events=%d want 1", n)
	}
	var fin, tot int
	if err := e.pool.QueryRow(e.ctx, `SELECT (payload->>'finished')::int, (payload->>'total')::int FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2`,
		eventbus.TopicAssignmentDueSummary, a.Id).Scan(&fin, &tot); err != nil || fin != 1 || tot != 2 {
		t.Fatalf("summary counts %d/%d err=%v", fin, tot, err)
	}
}

func TestAssignmentReminderSkipsSmoke(t *testing.T) {
	e := newLifeEnv(t)
	_, classID, invCode, actx := e.classWithTeacher()
	s1, _ := e.join(invCode, "甲")
	s2, _ := e.join(invCode, "乙")
	s3, _ := e.join(invCode, "丙")
	e.exec(`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`)
	var kp int64
	if err := e.pool.QueryRow(e.ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, 'KP-S', 3) RETURNING id`).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	a, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "t", KpId: kp, DueAt: tsOf(time.Now().Add(72 * time.Hour))})
	if err != nil {
		t.Fatal(err)
	}
	e.exec(`UPDATE assignments SET due_at = now() + interval '12 hours', reminders_set_at = now() - interval '3 days' WHERE id = $1`, a.Id)
	e.exec(`UPDATE assignment_students SET created_at = now() - interval '3 days' WHERE assignment_id = $1`, a.Id)
	e.exec(`UPDATE class_members SET suspended_at = now() WHERE class_id = $1 AND user_id = $2`, classID, s2)
	if _, err := e.srv.LeaveClass(mustCtx(e, s3), &orgv1.LeaveClassRequest{ClassId: classID}); err != nil {
		t.Fatal(err)
	}
	e.srv.SweepRemindersOnce(e.ctx)
	if n := e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2`, eventbus.TopicAssignmentDueSoon, a.Id); n != 1 {
		t.Fatalf("only the active student may be reminded, got %d (s1=%s)", n, s1)
	}
	// 撤回后：新的候选也不再提醒；再次派发被拒
	if _, err := e.srv.WithdrawAssignment(actx, &orgv1.WithdrawAssignmentRequest{AssignmentId: a.Id}); err != nil {
		t.Fatal(err)
	}
	e.exec(`UPDATE assignments SET due_at = now() - interval '1 hour' WHERE id = $1`, a.Id)
	e.srv.SweepRemindersOnce(e.ctx)
	if n := e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2`, eventbus.TopicAssignmentDueSummary, a.Id); n != 0 {
		t.Fatalf("withdrawn assignment must not get a summary: %d", n)
	}
	if _, err := e.srv.RedispatchAssignment(actx, &orgv1.RedispatchAssignmentRequest{AssignmentId: a.Id}); !strings.Contains(errStr(err), "ASSIGNMENT_WITHDRAWN") {
		t.Fatalf("redispatch withdrawn: %v", err)
	}
}

func errStr(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}

func tsOf(t time.Time) *timestamppb.Timestamp { return timestamppb.New(t) }

func mustCtx(e *lifeEnv, u uuid.UUID) context.Context {
	return auth.ContextWithClaims(e.ctx, &auth.Claims{UserID: u})
}

func absDur(d time.Duration) time.Duration {
	if d < 0 {
		return -d
	}
	return d
}
