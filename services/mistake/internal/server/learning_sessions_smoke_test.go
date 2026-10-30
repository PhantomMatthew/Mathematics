package server

import (
	"context"
	"encoding/json"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

type sessionTestResponse struct {
	Session    *learningSessionView     `json:"session"`
	Reminder   *learningSessionReminder `json:"reminder"`
	ServerTime time.Time                `json:"server_time"`
	OwnerOnly  bool                     `json:"owner_only"`
}

func sessionTestContext(uid, device uuid.UUID) context.Context {
	return auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uid, DeviceID: device, Type: auth.TokenAccess})
}

func sessionTestStart(device uuid.UUID) map[string]any {
	return map[string]any{"id": uuid.NewString(), "device_id": device.String(), "goal": "自主复习",
		"work_minutes": 25, "break_minutes": 5, "reminders_enabled": true, "time_zone": "Asia/Shanghai"}
}

func sessionTestAt(t *testing.T, f *coordinationFixture, ctx context.Context, op string, req any, now time.Time) (sessionTestResponse, error) {
	t.Helper()
	tx, err := f.pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1,34))`, f.owner.String()); err != nil {
		t.Fatal(err)
	}
	raw, err := learningSessionOperation(ctx, tx, f.owner, "learning.session."+op, notebookValue(req), now)
	if err != nil {
		return sessionTestResponse{}, notebookDBError(err)
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	var out sessionTestResponse
	if err := json.Unmarshal(raw, &out); err != nil {
		t.Fatal(err)
	}
	if !out.OwnerOnly || !out.ServerTime.Equal(now) {
		t.Fatal("missing response boundary")
	}
	return out, nil
}

func sessionMustAt(t *testing.T, f *coordinationFixture, ctx context.Context, op string, req any, now time.Time) sessionTestResponse {
	t.Helper()
	out, err := sessionTestAt(t, f, ctx, op, req, now)
	if err != nil {
		t.Fatalf("%s: %v", op, err)
	}
	return out
}

func sessionTestCommand(s *learningSessionView, device uuid.UUID, action string) map[string]any {
	return map[string]any{"id": s.ID, "device_id": device.String(), "request_id": uuid.NewString(), "action": action, "expected_revision": s.Revision}
}

func sessionTestHeartbeat(s *learningSessionView, device uuid.UUID) map[string]any {
	return map[string]any{"id": s.ID, "device_id": device.String(), "expected_revision": s.Revision}
}

func sessionForceDue(t *testing.T, f *coordinationFixture, id string, now time.Time) {
	t.Helper()
	f.exec(`UPDATE learning_sessions SET state=jsonb_set(jsonb_set(jsonb_set(state,
		'{confirmed_at}',to_jsonb($2::timestamptz-interval '15 seconds')),
		'{view,lease_until}',to_jsonb($2::timestamptz+interval '30 seconds')),
		'{cycle_nanos}',to_jsonb((state#>>'{threshold_nanos}')::bigint-15000000000)) WHERE id=$1`, id, now)
}

func TestLearningSessionOwnerDeviceDefaultsAndAnalyticsIsolationSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	now := time.Now().UTC()
	device := uuid.New()
	ctx := sessionTestContext(f.owner, device)
	empty := map[string]any{}
	if out := sessionMustAt(t, f, ctx, "current", empty, now); out.Session != nil || out.Reminder != nil {
		t.Fatal("default session present")
	}
	for _, op := range []string{"current", "get", "start", "heartbeat", "command", "delete"} {
		if _, err := f.call(f.delegate("read_progress"), "learning.session."+op, empty); status.Code(err) != codes.PermissionDenied {
			t.Fatalf("family %s: %v", op, err)
		}
	}
	start := sessionTestStart(device)
	if _, err := sessionTestAt(t, f, f.ctx(f.owner), "start", start, now); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("missing JWT device: %v", err)
	}
	start["device_id"] = uuid.NewString()
	if _, err := sessionTestAt(t, f, ctx, "start", start, now); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("body spoof: %v", err)
	}
	start["device_id"] = device.String()
	out := sessionMustAt(t, f, ctx, "start", start, now)
	if out.Session.Status != "working" || out.Session.WorkRemainingSeconds != 1500 || out.Session.Revision != 1 {
		t.Fatalf("bad start %+v", out)
	}
	if analyticsCount(t, f, "learning_analytics_preferences") != 0 {
		t.Fatal("timer enabled analysis")
	}
	f.must(ctx, "learning.analytics.delete", empty)
	current := f.must(ctx, "learning.session.current", empty)
	if current["session"] == nil {
		t.Fatal("analytics erase removed independent business session")
	}
	retry := sessionMustAt(t, f, ctx, "start", start, now.Add(time.Second))
	if retry.Session.Revision != 1 || !retry.Session.LeaseUntil.Equal(*out.Session.LeaseUntil) {
		t.Fatal("start replay restarted lease")
	}
	out = sessionMustAt(t, f, ctx, "heartbeat", sessionTestHeartbeat(out.Session, device), now.Add(15*time.Second))
	out = sessionMustAt(t, f, ctx, "command", sessionTestCommand(out.Session, device, "resume"), now.Add(30*time.Second))
	out = sessionMustAt(t, f, ctx, "heartbeat", sessionTestHeartbeat(out.Session, device), now.Add(45*time.Second))
	if out.Session.WorkElapsedSeconds != 30 {
		t.Fatal("same-device working resume retained unconfirmed background interval")
	}
	start["goal"] = "changed"
	if _, err := sessionTestAt(t, f, ctx, "start", start, now); status.Code(err) != codes.Aborted {
		t.Fatalf("different start payload: %v", err)
	}
	if _, err := f.call(f.ctx(f.stranger), "learning.session.get", map[string]any{"id": out.Session.ID}); status.Code(err) != codes.NotFound {
		t.Fatalf("foreign get: %v", err)
	}
	for _, bad := range []map[string]any{
		{"id": uuid.NewString(), "device_id": device.String(), "goal": "x", "work_minutes": 4, "break_minutes": 5, "reminders_enabled": true, "time_zone": "UTC"},
		{"id": uuid.NewString(), "device_id": device.String(), "goal": "x", "work_minutes": 25, "break_minutes": 31, "reminders_enabled": true, "time_zone": "UTC"},
		{"id": uuid.NewString(), "device_id": device.String(), "goal": "x", "work_minutes": 25, "break_minutes": 5, "time_zone": "UTC"},
		{"id": uuid.NewString(), "device_id": device.String(), "goal": "x", "work_minutes": 25, "break_minutes": 5, "reminders_enabled": true, "time_zone": "Local"},
	} {
		if _, err := sessionTestAt(t, f, ctx, "start", bad, now); status.Code(err) != codes.InvalidArgument {
			t.Fatalf("invalid start accepted: %v", err)
		}
	}
}

func TestLearningSession25MinuteHeartbeatBreakAndCrashSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	now := time.Now().UTC()
	device := uuid.New()
	ctx := sessionTestContext(f.owner, device)
	start := sessionTestStart(device)
	out := sessionMustAt(t, f, ctx, "start", start, now)
	for i := 1; i <= 100; i++ {
		at := now.Add(time.Duration(i) * 15 * time.Second)
		req := sessionTestHeartbeat(out.Session, device)
		out = sessionMustAt(t, f, ctx, "heartbeat", req, at)
		if i == 1 {
			lease := *out.Session.LeaseUntil
			if _, err := sessionTestAt(t, f, ctx, "heartbeat", req, at.Add(time.Second)); status.Code(err) != codes.Aborted {
				t.Fatalf("heartbeat retry counted: %v", err)
			}
			read := sessionMustAt(t, f, ctx, "get", map[string]any{"id": out.Session.ID}, at.Add(5*time.Second))
			if read.Session.WorkElapsedSeconds != 15 || !read.Session.LeaseUntil.Equal(lease) {
				t.Fatal("GET extended work")
			}
		}
	}
	if out.Session.WorkElapsedSeconds != 1500 || out.Reminder == nil || out.Reminder.Kind != "break_due" {
		t.Fatalf("missing due after 25 minutes: %+v", out)
	}
	dueID := out.Reminder.ID
	at := now.Add(25 * time.Minute)
	out = sessionMustAt(t, f, ctx, "get", map[string]any{"id": out.Session.ID}, at.Add(time.Second))
	if out.Reminder == nil || out.Reminder.ID != dueID {
		t.Fatal("poll created new alert")
	}
	rest := sessionTestCommand(out.Session, device, "start_break")
	out = sessionMustAt(t, f, ctx, "command", rest, at.Add(time.Second))
	if out.Session.Status != "resting" || out.Reminder != nil {
		t.Fatal("explicit break failed")
	}
	out = sessionMustAt(t, f, ctx, "get", map[string]any{"id": out.Session.ID}, at.Add(5*time.Minute+time.Second))
	if out.Session.Status != "paused" || out.Session.PauseReason != "break_complete" || out.Session.WorkElapsedSeconds != 1500 ||
		out.Reminder == nil || out.Reminder.Kind != "resume_ready" {
		t.Fatalf("break auto-resumed or worked: %+v", out)
	}
	out = sessionMustAt(t, f, ctx, "command", sessionTestCommand(out.Session, device, "resume"), at.Add(6*time.Minute))
	if out.Session.Status != "working" {
		t.Fatal("resume failed")
	}
	out = sessionMustAt(t, f, ctx, "heartbeat", sessionTestHeartbeat(out.Session, device), at.Add(7*time.Minute))
	if out.Session.Status != "paused" || out.Session.PauseReason != "lease_expired" || out.Session.WorkElapsedSeconds != 1500 || out.Session.LeaseUntil != nil {
		t.Fatal("crash gap invented time")
	}
	if _, err := sessionTestAt(t, f, ctx, "heartbeat", sessionTestHeartbeat(out.Session, device), at.Add(7*time.Minute+time.Second)); status.Code(err) != codes.Aborted {
		t.Fatalf("paused heartbeat resumed: %v", err)
	}
}

func TestLearningSessionReplayEraseTakeoverAndSoftDeleteSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	now := time.Now().UTC()
	first, second := uuid.New(), uuid.New()
	ctx := sessionTestContext(f.owner, first)
	other := sessionTestContext(f.owner, second)
	start := sessionTestStart(first)
	out := sessionMustAt(t, f, ctx, "start", start, now)
	out = sessionMustAt(t, f, ctx, "heartbeat", sessionTestHeartbeat(out.Session, first), now.Add(15*time.Second))
	if _, err := sessionTestAt(t, f, other, "heartbeat", sessionTestHeartbeat(out.Session, second), now.Add(20*time.Second)); status.Code(err) != codes.Aborted {
		t.Fatalf("other device counted: %v", err)
	}
	if _, err := sessionTestAt(t, f, other, "command", sessionTestCommand(out.Session, second, "configure"), now.Add(20*time.Second)); status.Code(err) != codes.InvalidArgument {
		t.Fatal("empty configure accepted")
	}
	pause := sessionTestCommand(out.Session, second, "pause")
	pause["reason"] = "background"
	out = sessionMustAt(t, f, other, "command", pause, now.Add(20*time.Second))
	if out.Session.WorkElapsedSeconds != 15 || out.Session.PauseReason != "background" {
		t.Fatal("pause invented time")
	}
	stale := sessionTestCommand(out.Session, second, "end")
	stale["expected_revision"] = out.Session.Revision - 1
	if _, err := sessionTestAt(t, f, other, "command", stale, now.Add(21*time.Second)); status.Code(err) != codes.Aborted {
		t.Fatalf("stale command accepted: %v", err)
	}
	resume := sessionTestCommand(out.Session, second, "resume")
	out = sessionMustAt(t, f, other, "command", resume, now.Add(time.Hour))
	if out.Session.DeviceID != second.String() || out.Session.WorkElapsedSeconds != 15 {
		t.Fatal("takeover invented gap")
	}
	if _, err := sessionTestAt(t, f, ctx, "heartbeat", sessionTestHeartbeat(out.Session, first), now.Add(time.Hour+15*time.Second)); status.Code(err) != codes.Aborted {
		t.Fatal("old device heartbeat accepted")
	}
	out = sessionMustAt(t, f, other, "heartbeat", sessionTestHeartbeat(out.Session, second), now.Add(time.Hour+15*time.Second))
	if out.Session.WorkElapsedSeconds != 30 {
		t.Fatal("new device work not counted")
	}
	replay := sessionMustAt(t, f, other, "command", resume, now.Add(time.Hour+16*time.Second))
	if replay.Session.Revision != out.Session.Revision || replay.Session.WorkElapsedSeconds != 30 {
		t.Fatal("command retry reset session")
	}
	resume["action"] = "end"
	if _, err := sessionTestAt(t, f, other, "command", resume, now.Add(time.Hour+17*time.Second)); status.Code(err) != codes.Aborted {
		t.Fatal("request ID reused with different payload")
	}
	end := sessionTestCommand(out.Session, second, "end")
	out = sessionMustAt(t, f, other, "command", end, now.Add(time.Hour+18*time.Second))
	retry := sessionMustAt(t, f, ctx, "start", start, now.Add(2*time.Hour))
	if retry.Session.Status != "ended" || retry.Session.WorkElapsedSeconds != 30 {
		t.Fatal("start replay restarted ended session")
	}
	retry = sessionMustAt(t, f, other, "command", end, now.Add(2*time.Hour))
	if retry.Session.Status != "ended" || retry.Session.Revision != out.Session.Revision {
		t.Fatal("end replay changed state")
	}
	sessionMustAt(t, f, ctx, "delete", map[string]any{}, now.Add(2*time.Hour))
	if analyticsCount(t, f, "learning_session_commands") != 0 {
		t.Fatal("erase retained commands")
	}
	if _, err := sessionTestAt(t, f, ctx, "start", start, now.Add(2*time.Hour)); status.Code(err) != codes.Aborted {
		t.Fatalf("erase replay resurrected: %v", err)
	}
	start = sessionTestStart(first)
	out = sessionMustAt(t, f, ctx, "start", start, now.Add(3*time.Hour))
	f.exec(`UPDATE users SET deleted_at=clock_timestamp() WHERE id=$1`, f.owner)
	if analyticsCount(t, f, "learning_sessions") != 0 {
		t.Fatal("soft delete retained timer")
	}
	if _, err := f.call(ctx, "learning.session.current", map[string]any{}); status.Code(err) != codes.Unauthenticated {
		t.Fatalf("deleted account active: %v", err)
	}
	f.exec(`UPDATE users SET deleted_at=NULL WHERE id=$1`, f.owner)
	if current := f.must(ctx, "learning.session.current", map[string]any{}); current["session"] != nil {
		t.Fatal("restore reactivated")
	}
	if _, err := sessionTestAt(t, f, ctx, "start", start, now.Add(3*time.Hour)); status.Code(err) != codes.Aborted {
		t.Fatal("restored account replay restarted timer")
	}
	sessionMustAt(t, f, ctx, "start", sessionTestStart(first), now.Add(4*time.Hour))
}

func TestLearningSessionNotificationGatesFrequencySettingsSmoke(t *testing.T) {
	f := analyticsFixture(t)
	now := time.Date(2026, 10, 30, 12, 0, 0, 0, time.UTC)
	device := uuid.New()
	ctx := sessionTestContext(f.owner, device)
	out := sessionMustAt(t, f, ctx, "start", sessionTestStart(device), now)
	f.exec(`INSERT INTO notification_preferences(user_id,review_enabled,quiet_start,quiet_end,quiet_timezone)
		VALUES($1,true,'11:00','13:00','UTC')`, f.owner)
	sessionForceDue(t, f, out.Session.ID, now.Add(15*time.Second))
	out = sessionMustAt(t, f, ctx, "heartbeat", sessionTestHeartbeat(out.Session, device), now.Add(15*time.Second))
	if out.Reminder != nil {
		t.Fatal("quiet hours bypassed")
	}
	f.exec(`UPDATE notification_preferences SET quiet_start=NULL,quiet_end=NULL,quiet_timezone=NULL,review_enabled=false WHERE user_id=$1`, f.owner)
	out = sessionMustAt(t, f, ctx, "get", map[string]any{"id": out.Session.ID}, now.Add(16*time.Second))
	if out.Reminder != nil {
		t.Fatal("review optout bypassed")
	}
	f.exec(`UPDATE notification_preferences SET review_enabled=true WHERE user_id=$1`, f.owner)
	out = sessionMustAt(t, f, ctx, "get", map[string]any{"id": out.Session.ID}, now.Add(17*time.Second))
	if out.Reminder == nil {
		t.Fatal("gated due lost instead of waiting")
	}
	first := out.Reminder.ID
	snooze := sessionTestCommand(out.Session, device, "snooze")
	snooze["minutes"] = 1
	out = sessionMustAt(t, f, ctx, "command", snooze, now.Add(18*time.Second))
	if out.Reminder != nil || out.Session.WorkRemainingSeconds != 60 {
		t.Fatal("snooze ignored")
	}
	sessionForceDue(t, f, out.Session.ID, now.Add(30*time.Second))
	out = sessionMustAt(t, f, ctx, "heartbeat", sessionTestHeartbeat(out.Session, device), now.Add(30*time.Second))
	if out.Reminder != nil {
		t.Fatal("new reminder bypassed 30-second gate")
	}
	out = sessionMustAt(t, f, ctx, "get", map[string]any{"id": out.Session.ID}, now.Add(47*time.Second))
	if out.Reminder == nil || out.Reminder.ID == first {
		t.Fatal("frequency-gated reminder not delivered")
	}
	f.exec(`UPDATE notification_preferences SET review_enabled=false WHERE user_id=$1`, f.owner)
	out = sessionMustAt(t, f, ctx, "get", map[string]any{"id": out.Session.ID}, now.Add(47*time.Second))
	if out.Reminder != nil {
		t.Fatal("previously delivered banner bypassed current optout")
	}
	f.exec(`UPDATE notification_preferences SET review_enabled=true WHERE user_id=$1`, f.owner)
	config := sessionTestCommand(out.Session, device, "configure")
	config["reminders_enabled"] = false
	out = sessionMustAt(t, f, ctx, "command", config, now.Add(48*time.Second))
	if out.Reminder != nil {
		t.Fatal("session reminder switch ignored")
	}
	rest := sessionTestCommand(out.Session, device, "start_break")
	out = sessionMustAt(t, f, ctx, "command", rest, now.Add(49*time.Second))
	if out.Session.Status != "resting" {
		t.Fatal("off blocked manual break")
	}
	config = sessionTestCommand(out.Session, device, "configure")
	config["work_minutes"] = 10
	config["break_minutes"] = 2
	out = sessionMustAt(t, f, ctx, "command", config, now.Add(50*time.Second))
	if out.Session.WorkRemainingSeconds != 600 || !out.Session.BreakUntil.Equal(now.Add(170*time.Second)) {
		t.Fatal("timing reset not applied from configuration")
	}
	out = sessionMustAt(t, f, ctx, "command", sessionTestCommand(out.Session, device, "skip_break"), now.Add(51*time.Second))
	if out.Session.Status != "paused" || out.Session.BreakUntil != nil || out.Reminder != nil {
		t.Fatal("skip auto-resumed or delivered while disabled")
	}
}

func TestLearningSessionConcurrentStartsQuotaAndRetentionSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	device := uuid.New()
	ctx := sessionTestContext(f.owner, device)
	var wg sync.WaitGroup
	errs := make(chan error, 2)
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := f.call(ctx, "learning.session.start", sessionTestStart(device))
			errs <- err
		}()
	}
	wg.Wait()
	close(errs)
	success := 0
	for err := range errs {
		if err == nil {
			success++
		} else if c := status.Code(err); c != codes.Aborted && c != codes.AlreadyExists {
			t.Fatalf("unexpected concurrency error: %v", err)
		}
	}
	if success != 1 || analyticsCount(t, f, "learning_sessions") != 1 {
		t.Fatal("concurrent starts created overlapping sessions")
	}
	var id string
	if err := f.pool.QueryRow(ctx, `SELECT id::text FROM learning_sessions WHERE user_id=$1`, f.owner).Scan(&id); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC()
	f.exec(`INSERT INTO learning_session_commands(request_id,session_id,user_id,fingerprint,created_at)
		SELECT gen_random_uuid(),$1,$2,'old-receipt',$3 FROM generate_series(1,1000)`, id, f.owner, now.AddDate(0, 0, -8))
	current := sessionMustAt(t, f, ctx, "current", map[string]any{}, now)
	if _, err := sessionTestAt(t, f, ctx, "command", sessionTestCommand(current.Session, device, "pause"), now); status.Code(err) != codes.ResourceExhausted {
		t.Fatalf("unbounded command receipts: %v", err)
	}
	f.exec(`UPDATE learning_sessions SET updated_at=$2 WHERE id=$1`, id, now.AddDate(0, 0, -8))
	f.exec(`UPDATE learning_session_ids SET expires_at=$2 WHERE user_id=$1`, f.owner, now.AddDate(0, 0, -1))
	if err := RunLearningReports(ctx, f.pool, now); err != nil {
		t.Fatal(err)
	}
	if analyticsCount(t, f, "learning_sessions") != 0 || analyticsCount(t, f, "learning_session_ids") != 0 ||
		analyticsCount(t, f, "learning_session_commands") != 0 {
		t.Fatal("analytics-off maintenance retained expired data")
	}
	f.exec(`INSERT INTO learning_session_ids(id,user_id,fingerprint,expires_at)
		SELECT gen_random_uuid(),$1,'tombstone',$2 FROM generate_series(1,200)`, f.owner, now.AddDate(0, 0, 7))
	if _, err := sessionTestAt(t, f, ctx, "start", sessionTestStart(device), now); status.Code(err) != codes.ResourceExhausted {
		t.Fatalf("unbounded IDs: %v", err)
	}
	sessionMustAt(t, f, ctx, "delete", map[string]any{}, now.Add(time.Hour))
	var latest time.Time
	if err := f.pool.QueryRow(ctx, `SELECT max(expires_at) FROM learning_session_ids WHERE user_id=$1`, f.owner).Scan(&latest); err != nil {
		t.Fatal(err)
	}
	if !latest.Equal(now.AddDate(0, 0, 7)) {
		t.Fatal("repeat erase extended old tombstone retention")
	}
}
