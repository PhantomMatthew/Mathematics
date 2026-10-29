package server

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"

	"github.com/phantommatthew/mathematics/pkg/delayqueue"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/services/org/internal/repo/sqlcdb"
)

// 作业提醒：org-svc 持有班级/成员/作业事实，负责「该不该推、推给谁」；
// 推送本身（设备令牌 / provider）由 notification-svc 消费 assignment.* 事件完成。
// 幂等：assignment_reminders 抢占行 + outbox 同事务写入 + 确定性 event_id（notification 侧 processed_events 再去重）。

const (
	kindAssigned   = "ASSIGNED"
	kindDueSoon    = "DUE_SOON"
	kindDueSummary = "DUE_SUMMARY"

	dueSoonLead       = 24 * time.Hour
	assignedTTL       = 24 * time.Hour
	summaryTTL        = 24 * time.Hour
	reminderRetryWait = time.Minute
	reminderPollEvery = 15 * time.Second
)

// ReminderQueue 延迟队列抽象：*delayqueue.Queue 满足；测试可注入 fake。
type ReminderQueue interface {
	Push(ctx context.Context, member string, at time.Time, payload []byte) error
	PopDue(ctx context.Context, now time.Time, limit int) ([]delayqueue.Message, error)
}

type reminderJob struct {
	Kind         string `json:"k"`
	AssignmentID string `json:"a"`
	UserID       string `json:"u,omitempty"`
}

func dueSoonMember(aid, uid uuid.UUID) string { return "due:" + aid.String() + ":" + uid.String() }
func summaryMember(aid uuid.UUID) string      { return "sum:" + aid.String() }

// scheduleDueSoon 在 due_at-24h 排一条提醒；已进入 24h 窗口则不排（由「新作业」推送与 DB 扫描覆盖）。
func (s *OrgServer) scheduleDueSoon(ctx context.Context, aid uuid.UUID, due time.Time, users ...uuid.UUID) {
	if s.reminders == nil {
		return
	}
	at := due.Add(-dueSoonLead)
	if !at.After(time.Now()) {
		return
	}
	for _, u := range users {
		raw, _ := json.Marshal(reminderJob{Kind: kindDueSoon, AssignmentID: aid.String(), UserID: u.String()})
		if err := s.reminders.Push(ctx, dueSoonMember(aid, u), at, raw); err != nil {
			log.Printf("org reminders: schedule due-soon %s/%s: %v", aid, u, err)
		}
	}
}

func (s *OrgServer) scheduleSummary(ctx context.Context, aid uuid.UUID, due time.Time) {
	if s.reminders == nil {
		return
	}
	raw, _ := json.Marshal(reminderJob{Kind: kindDueSummary, AssignmentID: aid.String()})
	if err := s.reminders.Push(ctx, summaryMember(aid), due, raw); err != nil {
		log.Printf("org reminders: schedule summary %s: %v", aid, err)
	}
}

// publishReminder 在同一事务内抢占提醒行并写 outbox；返回是否真正发出。
func (s *OrgServer) publishReminder(ctx context.Context, tq *sqlcdb.Queries, tx pgx.Tx, kind, topic string, n eventbus.AssignmentNotice, publish bool) (bool, error) {
	aid, _ := uuid.Parse(n.AssignmentID)
	uid, _ := uuid.Parse(n.UserID)
	got, err := tq.ClaimAssignmentReminder(ctx, sqlcdb.ClaimAssignmentReminderParams{AssignmentID: aid, UserID: uid, Kind: kind})
	if err != nil {
		return false, err
	}
	if got == 0 || !publish {
		return false, nil
	}
	ev, err := eventbus.NewAssignmentEvent(topic, n)
	if err != nil {
		return false, err
	}
	if err := outbox.NewPublisher().PublishTx(ctx, tx, topic, n.UserID, ev); err != nil {
		return false, err
	}
	return true, nil
}

func minTime(a, b time.Time) time.Time {
	if a.Before(b) {
		return a
	}
	return b
}

// emitAssigned 学生的练习集创建成功后发「新作业」推送；资格不符（撤回/归档/挂起/已退班）静默跳过。
func (s *OrgServer) emitAssigned(ctx context.Context, aid, user uuid.UUID) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx) //nolint:errcheck
	tq := sqlcdb.New(tx)
	t, err := tq.GetAssignedPushTarget(ctx, sqlcdb.GetAssignedPushTargetParams{UserID: pgUUID(user), AssignmentID: aid})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	now := time.Now()
	n := eventbus.AssignmentNotice{
		AssignmentID: aid.String(), ClassID: t.ClassID.String(), ClassName: t.ClassName, Title: t.Title,
		UserID: user.String(), PracticeSetID: uuid.UUID(t.PracticeSetID.Bytes).String(), ExpiresAt: now.Add(assignedTTL),
	}
	if t.DueAt.Valid {
		d := t.DueAt.Time
		n.DueAt = &d
		n.ExpiresAt = minTime(n.ExpiresAt, d)
	}
	if _, err := s.publishReminder(ctx, tq, tx, kindAssigned, eventbus.TopicAssignmentAssigned, n, true); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// processDueSoon 复核资格后发「即将截止」。返回 error 表示需重试。
func (s *OrgServer) processDueSoon(ctx context.Context, aid, user uuid.UUID) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx) //nolint:errcheck
	tq := sqlcdb.New(tx)
	t, err := tq.GetDueSoonTarget(ctx, sqlcdb.GetDueSoonTargetParams{UserID: pgUUID(user), AssignmentID: aid})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil // 已完成 / 撤回 / 归档 / 挂起 / 已过期：跳过
	}
	if err != nil {
		return err
	}
	d := t.DueAt.Time
	n := eventbus.AssignmentNotice{
		AssignmentID: aid.String(), ClassID: t.ClassID.String(), ClassName: t.ClassName, Title: t.Title,
		UserID: user.String(), PracticeSetID: uuid.UUID(t.PracticeSetID.Bytes).String(), DueAt: &d, ExpiresAt: d,
	}
	if _, err := s.publishReminder(ctx, tq, tx, kindDueSoon, eventbus.TopicAssignmentDueSoon, n, true); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// processDueSummary 截止后给布置教师发一次「X/Y 人已完成」；只含聚合计数。
func (s *OrgServer) processDueSummary(ctx context.Context, aid uuid.UUID) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx) //nolint:errcheck
	tq := sqlcdb.New(tx)
	t, err := tq.GetDueSummaryTarget(ctx, aid)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	d := t.DueAt.Time
	n := eventbus.AssignmentNotice{
		AssignmentID: aid.String(), ClassID: t.ClassID.String(), ClassName: t.ClassName, Title: t.Title,
		UserID: t.CreatedBy.String(), DueAt: &d, ExpiresAt: time.Now().Add(summaryTTL),
		Finished: int(t.Finished), Total: int(t.Total),
	}
	if _, err := s.publishReminder(ctx, tq, tx, kindDueSummary, eventbus.TopicAssignmentDueSummary, n, t.Total > 0); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s *OrgServer) processJob(ctx context.Context, j reminderJob) error {
	aid, err := uuid.Parse(j.AssignmentID)
	if err != nil {
		return nil // 坏载荷无法重试
	}
	switch j.Kind {
	case kindDueSoon:
		uid, err := uuid.Parse(j.UserID)
		if err != nil {
			return nil
		}
		return s.processDueSoon(ctx, aid, uid)
	case kindDueSummary:
		return s.processDueSummary(ctx, aid)
	}
	return nil
}

// RunReminderWorker 轮询延迟队列处理到期提醒；PopDue 即认领（at-most-once），
// 处理失败时重排 1 分钟后重试，仍可能丢的部分由 SweepRemindersOnce 的 DB 扫描（随 RunSweeper 每轮执行）兜底。
func (s *OrgServer) RunReminderWorker(ctx context.Context) {
	if s.reminders == nil {
		return
	}
	t := time.NewTicker(reminderPollEvery)
	defer t.Stop()
	for {
		s.pollReminders(ctx)
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

func (s *OrgServer) pollReminders(ctx context.Context) {
	msgs, err := s.reminders.PopDue(ctx, time.Now(), 100)
	if err != nil {
		log.Printf("org reminders: pop: %v", err)
		return
	}
	for _, m := range msgs {
		var j reminderJob
		if json.Unmarshal(m.Payload, &j) != nil {
			continue
		}
		if err := s.processJob(ctx, j); err != nil {
			log.Printf("org reminders: process %s: %v (retry)", m.Member, err)
			if perr := s.reminders.Push(ctx, m.Member, time.Now().Add(reminderRetryWait), m.Payload); perr != nil {
				log.Printf("org reminders: requeue %s: %v", m.Member, perr)
			}
		}
	}
}

// SweepRemindersOnce DB 兜底：补发队列丢失 / 未配置 Redis 时漏掉的即将截止提醒与教师汇总。
func (s *OrgServer) SweepRemindersOnce(ctx context.Context) {
	q := sqlcdb.New(s.pool)
	soon, err := q.ListDueSoonCandidates(ctx)
	if err != nil {
		log.Printf("org reminders sweep: due-soon candidates: %v", err)
	}
	for _, c := range soon {
		if err := s.processDueSoon(ctx, c.AssignmentID, c.UserID); err != nil {
			log.Printf("org reminders sweep: due-soon %s/%s: %v", c.AssignmentID, c.UserID, err)
		}
	}
	sums, err := q.ListDueSummaryCandidates(ctx)
	if err != nil {
		log.Printf("org reminders sweep: summary candidates: %v", err)
	}
	for _, id := range sums {
		if err := s.processDueSummary(ctx, id); err != nil {
			log.Printf("org reminders sweep: summary %s: %v", id, err)
		}
	}
}
