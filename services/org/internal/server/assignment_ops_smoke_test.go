package server_test

import (
	"strings"
	"sync"
	"testing"
	"time"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	orgv1 "github.com/phantommatthew/mathematics/gen/org/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/org/internal/server"
)

func (e *lifeEnv) kp(name string) int64 {
	e.t.Helper()
	e.exec(`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`)
	var kp int64
	if err := e.pool.QueryRow(e.ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, $1, 3) RETURNING id`, name).Scan(&kp); err != nil {
		e.t.Fatal(err)
	}
	return kp
}

// 模拟「计划早已生效、学生早已派发」，让兜底扫描按当前 due_at 判定。
func (e *lifeEnv) backdate(aid string) {
	e.exec(`UPDATE assignments SET reminders_set_at = now() - interval '10 days' WHERE id = $1`, aid)
	e.exec(`UPDATE assignment_students SET created_at = now() - interval '10 days' WHERE assignment_id = $1`, aid)
}

func codeOf(err error) codes.Code { return status.Code(err) }

func TestReminderOffsetsMultiNoDuplicateSmoke(t *testing.T) {
	q := &fakeQueue{}
	e := newLifeEnv(t, server.WithReminderQueue(q))
	_, classID, invCode, actx := e.classWithTeacher()
	e.join(invCode, "甲")
	e.join(invCode, "乙")
	kp := e.kp("KP-M")

	// 校验：个数 / 范围 / 无 due_at
	bad := [][]int32{{1, 2, 3, 4}, {0}, {169}, {-1}}
	for _, offs := range bad {
		_, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "x", KpId: kp,
			DueAt: tsOf(time.Now().Add(200 * time.Hour)), SetReminderOffsets: true, ReminderOffsetsHours: offs})
		if codeOf(err) != codes.InvalidArgument {
			t.Fatalf("offsets %v: want InvalidArgument, got %v", offs, err)
		}
	}
	if _, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "x", KpId: kp,
		SetReminderOffsets: true, ReminderOffsetsHours: []int32{24}}); codeOf(err) != codes.InvalidArgument {
		t.Fatalf("offsets without due_at: %v", err)
	}

	// 偏移 48 的时间点已过（due 在 30h 后）→ 不排；24 / 1 各排 2 条；去重降序
	due := time.Now().Add(30 * time.Hour)
	a, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "多偏移", KpId: kp,
		DueAt: tsOf(due), SetReminderOffsets: true, ReminderOffsetsHours: []int32{1, 48, 24, 24}})
	if err != nil {
		t.Fatal(err)
	}
	if got := a.ReminderOffsetsHours; len(got) != 3 || got[0] != 48 || got[1] != 24 || got[2] != 1 {
		t.Fatalf("offsets = %v", got)
	}
	count := map[string]int{}
	for _, p := range q.adds {
		if strings.HasPrefix(p.member, "due:") {
			count[p.member[strings.LastIndex(p.member, ":")+1:]]++
		}
	}
	if count["48"] != 0 || count["24"] != 2 || count["1"] != 2 {
		t.Fatalf("scheduled per offset = %v", count)
	}

	due2 := func(h float64) { // 把截止时间挪到 now+h 小时，并让扫描认为计划早已生效
		e.exec(`UPDATE assignments SET due_at = now() + make_interval(secs => $2) WHERE id = $1`, a.Id, h*3600)
		e.backdate(a.Id)
	}
	events := func() int {
		return e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2`, eventbus.TopicAssignmentDueSoon, a.Id)
	}
	// 48h、24h 同时到点 → 每人只推最近的 24h 一条；重复扫描幂等
	due2(20)
	e.srv.SweepRemindersOnce(e.ctx)
	e.srv.SweepRemindersOnce(e.ctx)
	if n := events(); n != 2 {
		t.Fatalf("after 24h window: events=%d want 2", n)
	}
	if n := e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2 AND (payload->>'offset_hours')::int = 24`, eventbus.TopicAssignmentDueSoon, a.Id); n != 2 {
		t.Fatalf("offset_hours=24 events=%d", n)
	}
	// 进入 1h 窗口 → 再推一条（不同偏移），仍不重复
	due2(0.5)
	e.srv.SweepRemindersOnce(e.ctx)
	e.srv.SweepRemindersOnce(e.ctx)
	if n := events(); n != 4 {
		t.Fatalf("after 1h window: events=%d want 4", n)
	}
	if n := e.count(`SELECT count(*) FROM assignment_reminders WHERE assignment_id = $1 AND kind = 'DUE_SOON'`, a.Id); n != 6 {
		t.Fatalf("claim rows=%d want 6 (2 students x 3 offsets)", n)
	}
}

func TestReminderOffsetsEmptyAndDefaultSmoke(t *testing.T) {
	q := &fakeQueue{}
	e := newLifeEnv(t, server.WithReminderQueue(q))
	_, classID, invCode, actx := e.classWithTeacher()
	e.join(invCode, "甲")
	kp := e.kp("KP-E")
	def, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "默认", KpId: kp, DueAt: tsOf(time.Now().Add(72 * time.Hour))})
	if err != nil || len(def.ReminderOffsetsHours) != 1 || def.ReminderOffsetsHours[0] != 24 {
		t.Fatalf("default offsets: %v %v", def.GetReminderOffsetsHours(), err)
	}
	q.adds = nil
	none, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "不提醒", KpId: kp,
		DueAt: tsOf(time.Now().Add(72 * time.Hour)), SetReminderOffsets: true})
	if err != nil || len(none.ReminderOffsetsHours) != 0 {
		t.Fatalf("empty offsets: %v %v", none.GetReminderOffsetsHours(), err)
	}
	for _, p := range q.adds {
		if strings.HasPrefix(p.member, "due:") {
			t.Fatalf("empty offsets must not schedule due-soon: %+v", p)
		}
	}
	e.exec(`UPDATE assignments SET due_at = now() + interval '12 hours' WHERE id = $1`, none.Id)
	e.backdate(none.Id)
	e.srv.SweepRemindersOnce(e.ctx)
	if n := e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2`, eventbus.TopicAssignmentDueSoon, none.Id); n != 0 {
		t.Fatalf("empty offsets must not be swept: %d", n)
	}
}

func TestUpdateAssignmentRescheduleSmoke(t *testing.T) {
	q := &fakeQueue{}
	e := newLifeEnv(t, server.WithReminderQueue(q))
	_, classID, invCode, actx := e.classWithTeacher()
	_, sctx := e.join(invCode, "甲")
	e.join(invCode, "乙")
	kp := e.kp("KP-U")
	due := time.Now().Add(100 * time.Hour)
	a, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "改期", KpId: kp, DueAt: tsOf(due)})
	if err != nil {
		t.Fatal(err)
	}
	dueSoon := func(offset string) (n int, at time.Time) {
		for _, p := range q.adds {
			if strings.HasPrefix(p.member, "due:") && strings.HasSuffix(p.member, ":"+offset) {
				n++
				at = p.at
			}
		}
		return
	}

	if _, err := e.srv.UpdateAssignment(actx, &orgv1.UpdateAssignmentRequest{AssignmentId: a.Id}); codeOf(err) != codes.InvalidArgument {
		t.Fatalf("empty patch: %v", err)
	}
	if _, err := e.srv.UpdateAssignment(sctx, &orgv1.UpdateAssignmentRequest{AssignmentId: a.Id, SetDueAt: true, DueAt: tsOf(due)}); codeOf(err) != codes.PermissionDenied {
		t.Fatalf("student patch: %v", err)
	}
	if _, err := e.srv.UpdateAssignment(actx, &orgv1.UpdateAssignmentRequest{AssignmentId: a.Id, SetDueAt: true, DueAt: tsOf(time.Now().Add(-time.Hour))}); codeOf(err) != codes.InvalidArgument {
		t.Fatalf("past due: %v", err)
	}
	if _, err := e.srv.UpdateAssignment(actx, &orgv1.UpdateAssignmentRequest{AssignmentId: a.Id, SetReminderOffsets: true, ReminderOffsetsHours: []int32{1, 2, 3, 4}}); codeOf(err) != codes.InvalidArgument {
		t.Fatalf("too many offsets: %v", err)
	}

	// 改期 + 改偏移：按新计划重排（同 member 覆盖旧时间点）
	newDue := time.Now().Add(200 * time.Hour)
	q.adds = nil
	got, err := e.srv.UpdateAssignment(actx, &orgv1.UpdateAssignmentRequest{AssignmentId: a.Id,
		SetDueAt: true, DueAt: tsOf(newDue), SetReminderOffsets: true, ReminderOffsetsHours: []int32{24, 72}})
	if err != nil {
		t.Fatal(err)
	}
	if len(got.ReminderOffsetsHours) != 2 || got.ReminderOffsetsHours[0] != 72 || absDur(got.DueAt.AsTime().Sub(newDue)) > time.Second {
		t.Fatalf("patched view: %v %v", got.ReminderOffsetsHours, got.DueAt)
	}
	if n, at := dueSoon("72"); n != 2 || absDur(at.Sub(newDue.Add(-72*time.Hour))) > time.Second {
		t.Fatalf("72h reschedule: n=%d at=%v", n, at)
	}
	if n, at := dueSoon("24"); n != 2 || absDur(at.Sub(newDue.Add(-24*time.Hour))) > time.Second {
		t.Fatalf("24h reschedule: n=%d at=%v", n, at)
	}

	// 已发出的偏移不重复：24h 已发，改期后再扫描不再发
	due24 := func() {
		e.exec(`UPDATE assignments SET due_at = now() + interval '20 hours' WHERE id = $1`, a.Id)
		e.backdate(a.Id)
	}
	due24()
	e.srv.SweepRemindersOnce(e.ctx)
	soon := func() int {
		return e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2`, eventbus.TopicAssignmentDueSoon, a.Id)
	}
	if soon() != 2 {
		t.Fatalf("first window events=%d want 2", soon())
	}
	if _, err := e.srv.UpdateAssignment(actx, &orgv1.UpdateAssignmentRequest{AssignmentId: a.Id, SetDueAt: true, DueAt: tsOf(time.Now().Add(23 * time.Hour))}); err != nil {
		t.Fatal(err)
	}
	e.backdate(a.Id)
	e.srv.SweepRemindersOnce(e.ctx)
	if soon() != 2 {
		t.Fatalf("already-sent offset re-pushed: %d", soon())
	}

	// 改后偏移时间点已过去 → 跳过（不补发过时提醒）
	b, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "晚改", KpId: kp, DueAt: tsOf(time.Now().Add(100 * time.Hour))})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := e.srv.UpdateAssignment(actx, &orgv1.UpdateAssignmentRequest{AssignmentId: b.Id, SetDueAt: true, DueAt: tsOf(time.Now().Add(10 * time.Hour))}); err != nil {
		t.Fatal(err)
	}
	e.srv.SweepRemindersOnce(e.ctx)
	if n := e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2`, eventbus.TopicAssignmentDueSoon, b.Id); n != 0 {
		t.Fatalf("past offset must be skipped: %d", n)
	}
	// 清除截止时间后偏移不再生效；带偏移却无 due_at 被拒
	if _, err := e.srv.UpdateAssignment(actx, &orgv1.UpdateAssignmentRequest{AssignmentId: b.Id, SetDueAt: true, SetReminderOffsets: true, ReminderOffsetsHours: []int32{24}}); codeOf(err) != codes.InvalidArgument {
		t.Fatalf("offsets without due: %v", err)
	}
	if _, err := e.srv.UpdateAssignment(actx, &orgv1.UpdateAssignmentRequest{AssignmentId: b.Id, SetDueAt: true}); err != nil {
		t.Fatalf("clear due: %v", err)
	}

	// 撤回后不可改（409 ASSIGNMENT_WITHDRAWN）
	if _, err := e.srv.WithdrawAssignment(actx, &orgv1.WithdrawAssignmentRequest{AssignmentId: a.Id}); err != nil {
		t.Fatal(err)
	}
	_, err = e.srv.UpdateAssignment(actx, &orgv1.UpdateAssignmentRequest{AssignmentId: a.Id, SetReminderOffsets: true})
	if codeOf(err) != codes.AlreadyExists || !strings.Contains(errStr(err), "ASSIGNMENT_WITHDRAWN") {
		t.Fatalf("patch withdrawn: %v", err)
	}
}

func TestNudgeAssignmentSmoke(t *testing.T) {
	e := newLifeEnv(t)
	_, classID, invCode, actx := e.classWithTeacher()
	s1, _ := e.join(invCode, "甲")
	s2, s2ctx := e.join(invCode, "乙")
	s3, _ := e.join(invCode, "丙")
	s4, _ := e.join(invCode, "丁")
	_, outsider := e.user("外人")
	kp := e.kp("KP-N")
	a, err := e.srv.CreateAssignment(actx, &orgv1.CreateAssignmentRequest{ClassId: classID, Title: "催交", KpId: kp, DueAt: tsOf(time.Now().Add(48 * time.Hour))})
	if err != nil {
		t.Fatal(err)
	}
	// s1 已完成；s3 退班；s2 / s4 未完成
	e.exec(`UPDATE practice_sets SET status = 'FINISHED' WHERE id = (SELECT practice_set_id FROM assignment_students WHERE assignment_id = $1 AND user_id = $2)`, a.Id, s1)
	if _, err := e.srv.LeaveClass(mustCtx(e, s3), &orgv1.LeaveClassRequest{ClassId: classID}); err != nil {
		t.Fatal(err)
	}

	if _, err := e.srv.NudgeAssignment(s2ctx, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id}); codeOf(err) != codes.PermissionDenied {
		t.Fatalf("student nudge: %v", err)
	}
	if _, err := e.srv.NudgeAssignment(outsider, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id}); codeOf(err) != codes.NotFound {
		t.Fatalf("outsider nudge: %v", err)
	}
	nudges := func() int {
		return e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND payload->>'assignment_id' = $2`, eventbus.TopicAssignmentNudge, a.Id)
	}
	if nudges() != 0 {
		t.Fatal("rejected nudges must not publish")
	}

	resp, err := e.srv.NudgeAssignment(actx, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id})
	if err != nil || resp.Notified != 2 {
		t.Fatalf("nudge: %v %v", resp, err)
	}
	if nudges() != 2 {
		t.Fatalf("nudge events=%d want 2", nudges())
	}
	for _, u := range []string{s1.String(), s3.String()} {
		if n := e.count(`SELECT count(*) FROM outbox_events WHERE event_type = $1 AND message_key = $2`, eventbus.TopicAssignmentNudge, u); n != 0 {
			t.Fatalf("finished / departed student %s must not be nudged", u)
		}
	}
	// 载荷：自己的 practice_set，不含其他学生标识
	var payload string
	if err := e.pool.QueryRow(e.ctx, `SELECT payload::text FROM outbox_events WHERE event_type = $1 AND message_key = $2`, eventbus.TopicAssignmentNudge, s2.String()).Scan(&payload); err != nil {
		t.Fatal(err)
	}
	for _, other := range []string{s1.String(), s3.String(), s4.String()} {
		if strings.Contains(payload, other) {
			t.Fatalf("payload leaks %s: %s", other, payload)
		}
	}

	// 限流：6 小时内再催 → ResourceExhausted NUDGE_TOO_SOON + retry_after_s，不再发事件
	_, err = e.srv.NudgeAssignment(actx, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id})
	if codeOf(err) != codes.ResourceExhausted || !strings.Contains(errStr(err), "NUDGE_TOO_SOON") || !strings.Contains(errStr(err), "retry_after_s=") {
		t.Fatalf("second nudge: %v", err)
	}
	if nudges() != 2 {
		t.Fatalf("throttled nudge published: %d", nudges())
	}
	// 冷却过后可再催，且是新的事件（不被去重）
	e.exec(`UPDATE assignment_nudges SET last_nudged_at = now() - interval '7 hours' WHERE assignment_id = $1`, a.Id)
	if resp, err := e.srv.NudgeAssignment(actx, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id}); err != nil || resp.Notified != 2 {
		t.Fatalf("nudge after cooldown: %v %v", resp, err)
	}
	if nudges() != 4 {
		t.Fatalf("nudge events=%d want 4", nudges())
	}

	// 并发：同一时刻只有一个成功
	e.exec(`UPDATE assignment_nudges SET last_nudged_at = now() - interval '7 hours' WHERE assignment_id = $1`, a.Id)
	var wg sync.WaitGroup
	var mu sync.Mutex
	okN := 0
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, err := e.srv.NudgeAssignment(actx, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id}); err == nil {
				mu.Lock()
				okN++
				mu.Unlock()
			} else if codeOf(err) != codes.ResourceExhausted {
				t.Errorf("concurrent nudge: %v", err)
			}
		}()
	}
	wg.Wait()
	if okN != 1 || nudges() != 6 {
		t.Fatalf("concurrent: ok=%d events=%d (want 1 / 6)", okN, nudges())
	}

	// 全部完成：无对象，返回 0 且不消耗限流额度
	e.exec(`UPDATE practice_sets SET status = 'FINISHED' WHERE id IN (SELECT practice_set_id FROM assignment_students WHERE assignment_id = $1)`, a.Id)
	e.exec(`UPDATE assignment_nudges SET last_nudged_at = now() - interval '7 hours' WHERE assignment_id = $1`, a.Id)
	if resp, err := e.srv.NudgeAssignment(actx, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id}); err != nil || resp.Notified != 0 {
		t.Fatalf("nothing to nudge: %v %v", resp, err)
	}
	if n := e.count(`SELECT count(*) FROM assignment_nudges WHERE assignment_id = $1 AND last_nudged_at < now() - interval '1 hour'`, a.Id); n != 1 {
		t.Fatal("empty nudge must not consume the quota")
	}

	// 已过期超过 7 天 / 已撤回 → 409
	e.exec(`UPDATE practice_sets SET status = 'READY' WHERE id IN (SELECT practice_set_id FROM assignment_students WHERE assignment_id = $1)`, a.Id)
	e.exec(`UPDATE assignments SET due_at = now() - interval '8 days' WHERE id = $1`, a.Id)
	if _, err := e.srv.NudgeAssignment(actx, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id}); codeOf(err) != codes.FailedPrecondition || !strings.Contains(errStr(err), "ASSIGNMENT_EXPIRED") {
		t.Fatalf("expired nudge: %v", err)
	}
	e.exec(`UPDATE assignments SET due_at = now() - interval '1 day' WHERE id = $1`, a.Id)
	if _, err := e.srv.NudgeAssignment(actx, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id}); err != nil {
		t.Fatalf("recently overdue nudge should work: %v", err)
	}
	if _, err := e.srv.WithdrawAssignment(actx, &orgv1.WithdrawAssignmentRequest{AssignmentId: a.Id}); err != nil {
		t.Fatal(err)
	}
	if _, err := e.srv.NudgeAssignment(actx, &orgv1.NudgeAssignmentRequest{AssignmentId: a.Id}); codeOf(err) != codes.AlreadyExists && codeOf(err) != codes.FailedPrecondition {
		t.Fatalf("withdrawn nudge: %v", err)
	}
}
