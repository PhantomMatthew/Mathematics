package server

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func analyticsFixture(t *testing.T) *coordinationFixture {
	t.Helper()
	f := newCoordinationFixture(t)
	t.Cleanup(func() {
		f.exec(`DELETE FROM notification_preferences WHERE user_id=$1`, f.owner)
	})
	return f
}

func analyticsAt(t *testing.T, f *coordinationFixture, op string, input any, now time.Time) (map[string]any, error) {
	t.Helper()
	ctx := f.ctx(f.owner)
	tx, err := f.pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtextextended($1,34))`, f.owner.String()); err != nil {
		t.Fatal(err)
	}
	raw, err := learningAnalyticsOperation(ctx, tx, f.owner, op, notebookValue(input), now)
	if err != nil {
		return nil, notebookDBError(err)
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	var result map[string]any
	if err := json.Unmarshal(raw, &result); err != nil {
		t.Fatal(err)
	}
	return result, nil
}

func analyticsEnable(f *coordinationFixture) {
	f.must(f.ctx(f.owner), "learning.analytics.preferences.update", map[string]any{"enabled": true, "expected_revision": 0})
}

func analyticsCount(t *testing.T, f *coordinationFixture, table string) int {
	t.Helper()
	var n int
	if err := f.pool.QueryRow(context.Background(), `SELECT count(*) FROM `+table+` WHERE user_id=$1`, f.owner).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

func analyticsRecurrence(f *coordinationFixture, now time.Time) (string, string) {
	correction, redo := uuid.NewString(), uuid.NewString()
	f.exec(`INSERT INTO mistake_attempts(id,user_id,mistake_id,kind,answer,is_correct,created_at)
		VALUES($1,$2,$3,'correction','PRIVATE_CORRECTION',true,$4),($5,$2,$3,'redo','PRIVATE_REDO',false,$6)`,
		correction, f.owner, f.mistake, now.Add(-3*time.Hour), redo, now.Add(-2*time.Hour))
	return correction, redo
}

func TestLearningAnalyticsConsentFeedbackAndSourceDeletionSmoke(t *testing.T) {
	f := analyticsFixture(t)
	ctx := f.ctx(f.owner)
	empty := map[string]any{}
	p := f.must(ctx, "learning.analytics.preferences.get", empty)
	if p["enabled"] != false || p["revision"] != float64(0) || p["raw_events_collected"] != false || p["policy_version"] != analyticsPolicy || p["retention_days"] != float64(90) {
		t.Fatalf("unsafe defaults: %+v", p)
	}
	// Malformed privileged fixture proves default-off performs no source analysis.
	poison := uuid.New()
	f.exec(`INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'check',
		jsonb_build_object('mistake_id',$3::text,'submission',jsonb_build_object('submitted_at','not a timestamp')))`, poison, f.owner, f.mistake)
	off := f.must(ctx, "learning.analytics.get", empty)
	if off["enabled"] != false || off["status"] != "disabled" || len(off["evidence"].([]any)) != 0 {
		t.Fatalf("off analyzed sources: %+v", off)
	}
	f.exec(`DELETE FROM priority_learning_documents WHERE id=$1`, poison)
	for _, op := range []string{"learning.analytics.preferences.get", "learning.analytics.preferences.update", "learning.analytics.get", "learning.analytics.delete", "learning.analytics.feedback", "learning.analytics.feedback.list",
		"learning.report.subscription.get", "learning.report.subscription.update", "learning.report.list", "learning.report.get"} {
		if _, err := f.call(f.delegate("read_progress"), op, empty); status.Code(err) != codes.PermissionDenied {
			t.Fatalf("delegated %s got %v", op, err)
		}
	}
	f.must(ctx, "learning.progress.get", empty)
	f.must(ctx, "learning.diagnosis.get", empty)
	f.must(ctx, "learning.daily.get", map[string]any{"time_zone": "UTC", "date": time.Now().UTC().Format("2006-01-02")})
	if _, err := f.call(ctx, "learning.report.subscription.update", map[string]any{"weekly": true, "monthly": false, "time_zone": "UTC", "expected_revision": 0}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("subscribed without consent: %v", err)
	}
	analyticsEnable(f)
	if _, err := f.call(ctx, "learning.analytics.preferences.update", map[string]any{"enabled": false, "expected_revision": 0}); status.Code(err) != codes.Aborted {
		t.Fatalf("stale preferences accepted: %v", err)
	}
	correction, redo := analyticsRecurrence(f, time.Now().UTC())
	companion := f.must(f.delegate("companion_work"), "learning.companion.create", map[string]any{"id": uuid.NewString(), "mistake_id": f.mistake,
		"answer": "PRIVATE_COMPANION", "status": "answered", "assistance": "none", "learner_participated": true})
	result := f.must(ctx, "learning.analytics.get", empty)
	if strings.Contains(string(notebookValue(result)), "PRIVATE_") || result["mastery_changed"] != false {
		t.Fatal("raw source data or mastery change leaked")
	}
	evidence := map[string]string{}
	for _, raw := range result["evidence"].([]any) {
		e := raw.(map[string]any)
		evidence[e["source_id"].(string)] = e["id"].(string)
	}
	recID := ""
	assisted := false
	for _, raw := range result["recommendations"].([]any) {
		r := raw.(map[string]any)
		switch r["kind"] {
		case "reported_recurrence":
			ids := r["evidence_ids"].([]any)
			if len(ids) != 2 || ids[0] != evidence[correction] || ids[1] != evidence[redo] || r["action"].(map[string]any)["kind"] != "remediation" {
				t.Fatalf("untraceable recurrence: %+v", r)
			}
			recID = r["id"].(string)
		case "assisted_needs_independent_check":
			assisted = r["evidence_ids"].([]any)[0] == evidence[companion["id"].(string)]
		}
	}
	if recID == "" || !assisted {
		t.Fatalf("real source rules missing: %+v", result)
	}
	feedback := map[string]any{"id": uuid.NewString(), "recommendation_id": recID, "response": "correct", "note": "The original declaration was mistaken."}
	first := f.must(ctx, "learning.analytics.feedback", feedback)
	second := f.must(ctx, "learning.analytics.feedback", feedback)
	if string(notebookValue(first)) != string(notebookValue(second)) || analyticsCount(t, f, "learning_analytics_feedback") != 1 {
		t.Fatal("feedback replay changed or duplicated append-only row")
	}
	exported := f.must(ctx, "learning.analytics.feedback.list", map[string]any{"limit": 1})
	if len(exported["items"].([]any)) != 1 || exported["items"].([]any)[0].(map[string]any)["note"] != feedback["note"] {
		t.Fatal("feedback export omitted the user's actual note")
	}
	feedback["response"] = "dismiss"
	if _, err := f.call(ctx, "learning.analytics.feedback", feedback); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("feedback replay rewritten: %v", err)
	}
	feedback["id"], feedback["recommendation_id"] = uuid.NewString(), uuid.NewString()
	if _, err := f.call(ctx, "learning.analytics.feedback", feedback); status.Code(err) != codes.NotFound {
		t.Fatalf("fake recommendation accepted: %v", err)
	}
	feedback["recommendation_id"], feedback["note"] = recID, strings.Repeat("x", 501)
	if _, err := f.call(ctx, "learning.analytics.feedback", feedback); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("unbounded note accepted: %v", err)
	}
	updated := f.must(ctx, "learning.analytics.get", empty)
	for _, raw := range updated["recommendations"].([]any) {
		r := raw.(map[string]any)
		if r["id"] == recID && r["status"] != "corrected" {
			t.Fatal("feedback not reflected")
		}
	}
	f.exec(`UPDATE mistakes SET deleted_at=clock_timestamp() WHERE id=$1`, f.mistake)
	after := f.must(ctx, "learning.analytics.get", empty)
	if len(after["evidence"].([]any)) != 0 || len(after["recommendations"].([]any)) != 0 {
		t.Fatalf("deleted source remained visible: %+v", after)
	}
	feedback["note"] = ""
	if _, err := f.call(ctx, "learning.analytics.feedback", feedback); status.Code(err) != codes.NotFound {
		t.Fatalf("feedback accepted for deleted source: %v", err)
	}
}

func TestLearningAnalyticsEraseKeepsMonotonicConsentSmoke(t *testing.T) {
	f := analyticsFixture(t)
	ctx := f.ctx(f.owner)
	analyticsEnable(f)
	subInput := map[string]any{"weekly": true, "monthly": true, "time_zone": "Asia/Shanghai", "expected_revision": 0}
	sub := f.must(ctx, "learning.report.subscription.update", subInput)
	if sub["revision"] != float64(1) {
		t.Fatal("subscription revision missing")
	}
	analyticsRecurrence(f, time.Now())
	addDerived := func() {
		t.Helper()
		view := f.must(ctx, "learning.analytics.get", map[string]any{})
		recID := view["recommendations"].([]any)[0].(map[string]any)["id"]
		f.must(ctx, "learning.analytics.feedback", map[string]any{"id": uuid.NewString(), "recommendation_id": recID, "response": "dismiss"})
		f.exec(`UPDATE learning_report_subscriptions SET weekly_next=date_trunc('week',now() AT TIME ZONE time_zone) AT TIME ZONE time_zone WHERE user_id=$1`, f.owner)
		if err := RunLearningReports(context.Background(), f.pool, time.Now().UTC()); err != nil {
			t.Fatal(err)
		}
		if analyticsCount(t, f, "learning_reports") == 0 || analyticsCount(t, f, "learning_report_notifications") == 0 || analyticsCount(t, f, "learning_analytics_feedback") == 0 {
			t.Fatal("erasure fixture missing actual derived data")
		}
	}
	addDerived()
	backup := f.must(ctx, "backup.export", map[string]any{})
	if strings.Contains(string(notebookValue(backup)), `"learning_analytics_preferences"`) || strings.Contains(string(notebookValue(backup)), `"learning_report_subscriptions"`) {
		t.Fatal("consent included in portable backup")
	}
	for _, erase := range []string{"learning.analytics.delete", "learning.analytics.preferences.update"} {
		if erase == "learning.analytics.delete" {
			f.must(ctx, erase, map[string]any{})
		} else {
			f.must(ctx, erase, map[string]any{"enabled": false, "expected_revision": 3})
		}
		offSub := f.must(ctx, "learning.report.subscription.get", map[string]any{})
		if offSub["weekly"] != false || offSub["monthly"] != false || offSub["revision"].(float64) < 2 {
			t.Fatalf("subscription consent restored or revision reset: %+v", offSub)
		}
		if analyticsCount(t, f, "learning_reports") != 0 || analyticsCount(t, f, "learning_report_notifications") != 0 || analyticsCount(t, f, "learning_analytics_feedback") != 0 {
			t.Fatal("erasure retained actual derived data")
		}
		pref := f.must(ctx, "learning.analytics.preferences.get", map[string]any{})
		f.must(ctx, "learning.analytics.preferences.update", map[string]any{"enabled": true, "expected_revision": pref["revision"]})
		if _, err := f.call(ctx, "learning.report.subscription.update", subInput); status.Code(err) != codes.Aborted {
			t.Fatalf("delayed subscription revision0 reactivated after erase: %v", err)
		}
		subInput["expected_revision"] = float64(1)
		if _, err := f.call(ctx, "learning.report.subscription.update", subInput); status.Code(err) != codes.Aborted {
			t.Fatalf("old enabled subscription replayed: %v", err)
		}
	}
	currentSub := f.must(ctx, "learning.report.subscription.get", map[string]any{})
	f.must(ctx, "learning.report.subscription.update", map[string]any{"weekly": true, "monthly": false, "time_zone": "UTC", "expected_revision": currentSub["revision"]})
	addDerived()
	f.exec(`UPDATE users SET deleted_at=clock_timestamp() WHERE id=$1`, f.owner)
	if analyticsCount(t, f, "learning_analytics_feedback") != 0 || analyticsCount(t, f, "learning_reports") != 0 {
		t.Fatal("soft delete did not erase derived records")
	}
	if _, err := f.call(ctx, "learning.analytics.preferences.get", map[string]any{}); status.Code(err) != codes.Unauthenticated {
		t.Fatalf("deleted user retained access: %v", err)
	}
	f.exec(`UPDATE users SET deleted_at=NULL WHERE id=$1`, f.owner)
	p := f.must(ctx, "learning.analytics.preferences.get", map[string]any{})
	if p["enabled"] != false || p["revision"].(float64) < 5 {
		t.Fatalf("restore reactivated consent: %+v", p)
	}
	f.must(ctx, "backup.restore", backup)
	if after := f.must(ctx, "learning.analytics.preferences.get", map[string]any{}); after["enabled"] != false {
		t.Fatal("backup replay restored consent")
	}
	f.must(ctx, "learning.progress.get", map[string]any{})
	f.must(ctx, "learning.daily.get", map[string]any{"time_zone": "UTC", "date": time.Now().UTC().Format("2006-01-02")})
}

func TestLearningReportsPeriodicCalendarMultiworkerAndPrivacySmoke(t *testing.T) {
	f := analyticsFixture(t)
	analyticsEnable(f)
	loc, _ := time.LoadLocation("America/New_York")
	subscribed := time.Date(2026, 10, 26, 12, 0, 0, 0, loc)
	input := map[string]any{"weekly": true, "monthly": true, "time_zone": loc.String(), "expected_revision": 0}
	if _, err := analyticsAt(t, f, "learning.report.subscription.update", input, subscribed); err != nil {
		t.Fatal(err)
	}
	if err := RunLearningReports(context.Background(), f.pool, subscribed); err != nil {
		t.Fatal(err)
	}
	if analyticsCount(t, f, "learning_reports") != 0 {
		t.Fatal("enable flooded completed historical periods")
	}
	now := time.Date(2026, 11, 2, 12, 0, 0, 0, loc)
	analyticsRecurrence(f, now.Add(-48*time.Hour))
	var wg sync.WaitGroup
	errs := make(chan error, 6)
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			errs <- RunLearningReports(context.Background(), f.pool, now)
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			t.Fatal(err)
		}
	}
	if n := analyticsCount(t, f, "learning_reports"); n != 2 {
		t.Fatalf("multiworker produced %d reports, want exact weekly/monthly pair", n)
	}
	list, err := analyticsAt(t, f, "learning.report.list", map[string]any{"limit": 1}, now)
	if err != nil || len(list["items"].([]any)) != 1 || list["next_cursor"] == "" {
		t.Fatalf("missing export pagination: %+v %v", list, err)
	}
	page2, err := analyticsAt(t, f, "learning.report.list", map[string]any{"limit": 1, "cursor": list["next_cursor"]}, now)
	if err != nil || len(page2["items"].([]any)) != 1 || page2["next_cursor"] != "" {
		t.Fatalf("bad second page: %+v %v", page2, err)
	}
	var weeklyID uuid.UUID
	var start, end time.Time
	if err := f.pool.QueryRow(context.Background(), `SELECT id,window_start,window_end FROM learning_reports WHERE user_id=$1 AND period='weekly'`, f.owner).Scan(&weeklyID, &start, &end); err != nil {
		t.Fatal(err)
	}
	if start.In(loc).Format("2006-01-02 15:04") != "2026-10-26 00:00" || end.In(loc).Format("2006-01-02 15:04") != "2026-11-02 00:00" || end.Sub(start).Hours() != 169 {
		t.Fatalf("DST calendar period incorrect: %s %s", start, end)
	}
	detail, err := analyticsAt(t, f, "learning.report.get", map[string]any{"id": weeklyID}, now)
	if err != nil || detail["payload"].(map[string]any)["window_days"] != float64(7) || len(detail["payload"].(map[string]any)["findings"].([]any)) == 0 || strings.Contains(string(notebookValue(detail)), "PRIVATE_") {
		t.Fatalf("report not real analyzed evidence: %+v %v", detail, err)
	}
	if _, err := f.call(f.ctx(f.stranger), "learning.report.get", map[string]any{"id": weeklyID}); status.Code(err) != codes.NotFound {
		t.Fatalf("cross-owner report exposed: %v", err)
	}
	var delivered int
	if err := f.pool.QueryRow(context.Background(), `SELECT count(*) FROM learning_report_notifications WHERE user_id=$1 AND delivered_at IS NOT NULL`, f.owner).Scan(&delivered); err != nil || delivered != 1 {
		t.Fatalf("in-app frequency cap failed: %d %v", delivered, err)
	}
	f.exec(`UPDATE mistakes SET deleted_at=clock_timestamp() WHERE id=$1`, f.mistake)
	detail, err = analyticsAt(t, f, "learning.report.get", map[string]any{"id": weeklyID}, now)
	if err != nil || len(detail["payload"].(map[string]any)["evidence"].([]any)) != 0 {
		t.Fatalf("report leaked deleted source: %+v %v", detail, err)
	}
	f.must(f.ctx(f.owner), "learning.analytics.delete", map[string]any{})
	if analyticsCount(t, f, "learning_reports") != 0 || analyticsCount(t, f, "learning_report_notifications") != 0 {
		t.Fatal("erase retained report or notification")
	}
	if _, err := f.call(f.ctx(f.owner), "learning.report.get", map[string]any{"id": weeklyID}); status.Code(err) != codes.NotFound {
		t.Fatalf("deleted report accessible: %v", err)
	}
}

func TestLearningReportQuietHoursSendRecheckSmoke(t *testing.T) {
	f := analyticsFixture(t)
	analyticsEnable(f)
	now := time.Date(2026, 11, 2, 12, 0, 0, 0, time.UTC)
	if _, err := analyticsAt(t, f, "learning.report.subscription.update", map[string]any{"weekly": true, "monthly": false, "time_zone": "UTC", "expected_revision": 0}, now.AddDate(0, 0, -6)); err != nil {
		t.Fatal(err)
	}
	f.exec(`INSERT INTO notification_preferences(user_id,quiet_start,quiet_end,quiet_timezone) VALUES($1,'00:00','23:59','UTC')`, f.owner)
	if err := RunLearningReports(context.Background(), f.pool, now); err != nil {
		t.Fatal(err)
	}
	var report uuid.UUID
	var delivered *time.Time
	var after time.Time
	if err := f.pool.QueryRow(context.Background(), `SELECT report_id,delivered_at,deliver_after FROM learning_report_notifications WHERE user_id=$1`, f.owner).Scan(&report, &delivered, &after); err != nil {
		t.Fatal(err)
	}
	if delivered != nil || after.UTC().Format("15:04") != "23:59" {
		t.Fatalf("quiet-hours not respected: delivered=%v retry=%s", delivered, after)
	}
	f.exec(`UPDATE notification_preferences SET review_enabled=false WHERE user_id=$1`, f.owner)
	if err := RunLearningReports(context.Background(), f.pool, after.Add(time.Second)); err != nil {
		t.Fatal(err)
	}
	var dropped bool
	if err := f.pool.QueryRow(context.Background(), `SELECT delivered_at,dropped FROM learning_report_notifications WHERE report_id=$1`, report).Scan(&delivered, &dropped); err != nil || delivered != nil || !dropped {
		t.Fatalf("send-time opt-out recheck failed: delivered=%v dropped=%v err=%v", delivered, dropped, err)
	}
	// A second real due period is generated, source-deleted before the quiet-hour
	// retry, then disabled: neither cached evidence nor a pending notification survives.
	f.exec(`UPDATE notification_preferences SET review_enabled=true WHERE user_id=$1`, f.owner)
	next := now.AddDate(0, 0, 7)
	analyticsRecurrence(f, next.Add(-24*time.Hour))
	if err := RunLearningReports(context.Background(), f.pool, next); err != nil {
		t.Fatal(err)
	}
	f.exec(`UPDATE mistakes SET deleted_at=clock_timestamp() WHERE id=$1`, f.mistake)
	if err := RunLearningReports(context.Background(), f.pool, next.Add(12*time.Hour-time.Second)); err != nil {
		t.Fatal(err)
	}
	rows, err := f.pool.Query(context.Background(), `SELECT id FROM learning_reports WHERE user_id=$1`, f.owner)
	if err != nil {
		t.Fatal(err)
	}
	ids := []uuid.UUID{}
	for rows.Next() {
		var id uuid.UUID
		if err := rows.Scan(&id); err != nil {
			t.Fatal(err)
		}
		ids = append(ids, id)
	}
	rows.Close()
	for _, id := range ids {
		result, err := analyticsAt(t, f, "learning.report.get", map[string]any{"id": id}, next.Add(12*time.Hour))
		if err != nil || len(result["payload"].(map[string]any)["evidence"].([]any)) != 0 {
			t.Fatalf("deleted source leaked after notification: %+v %v", result, err)
		}
	}
	f.must(f.ctx(f.owner), "learning.analytics.delete", map[string]any{})
	if err := RunLearningReports(context.Background(), f.pool, next.Add(24*time.Hour)); err != nil {
		t.Fatal(err)
	}
	if analyticsCount(t, f, "learning_report_notifications") != 0 {
		t.Fatal("post-disable worker sent pending notification")
	}
}

func TestLearningAnalyticsRetentionAndBoundedSourcesSmoke(t *testing.T) {
	f := analyticsFixture(t)
	analyticsEnable(f)
	now := time.Now().UTC()
	f.exec(`INSERT INTO mistake_attempts(id,user_id,mistake_id,kind,created_at)
		SELECT gen_random_uuid(),$1,$2,'redo',$3::timestamptz-(n*interval '1 minute') FROM generate_series(1,205) n`, f.owner, f.mistake, now)
	result := f.must(f.ctx(f.owner), "learning.analytics.get", map[string]any{})
	coverage := result["coverage"].(map[string]any)
	if coverage["truncated"] != true || len(result["evidence"].([]any)) != analyticsSourceLimit || coverage["loaded_records"] != float64(analyticsSourceLimit) {
		t.Fatalf("source cap silently fabricated totals: %+v", coverage)
	}

}

func TestLearningAnalyticsIndependentEligibilityAndRestoredAssistanceSmoke(t *testing.T) {
	f := analyticsFixture(t)
	analyticsEnable(f)
	companion := f.must(f.delegate("companion_work"), "learning.companion.create", map[string]any{
		"id": uuid.NewString(), "mistake_id": f.mistake, "answer": "PRIVATE_ASSISTED_ANSWER", "status": "answered",
		"assistance": "none", "learner_participated": true})
	now := time.Now().UTC().Add(2 * time.Hour)
	task, problem := uuid.New(), uuid.New()
	f.exec(`INSERT INTO generation_tasks(id,user_id,mistake_id,gen_type) VALUES($1,$2,$3,'VARIANT')`, task, f.owner, f.mistake)
	f.exec(`INSERT INTO generated_problems(id,task_id,user_id,mistake_id,content,status,verify_method)
			VALUES($1,$2,$3,$4,'{"stem_text":"PRIVATE_CHECK_STEM","answer":"2"}','ACTIVE','CROSS_MODEL')`, problem, task, f.owner, f.mistake)
	correct := true
	check := evidenceCheck{ID: uuid.NewString(), MistakeID: f.mistake.String(), Kind: "transfer", ProblemID: problem.String(),
		Problem: evidenceProblem{StemText: "PRIVATE_CHECK_STEM"}, ExpectedAnswer: "2", CreatedAt: now.Add(-time.Hour),
		AvailableAt: now.Add(-time.Hour), Submission: &evidenceSubmission{SubmissionID: uuid.NewString(), Answer: "2",
			Independent: true, GradedBy: "objective", Eligible: true, IsCorrect: &correct, SubmittedAt: now.Add(-30 * time.Minute)}}
	f.exec(`INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'check',$3)`, check.ID, f.owner, notebookValue(check))
	read := func() map[string]any {
		t.Helper()
		result, err := analyticsAt(t, f, "learning.analytics.get", map[string]any{}, now)
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(notebookValue(result)), "PRIVATE_") {
			t.Fatal("check source answer/stem leaked")
		}
		return result
	}
	assert := func(wantEligible, wantAssisted, wantCheck bool) {
		t.Helper()
		result := read()
		foundCheck, eligible, assisted := false, false, false
		for _, raw := range result["evidence"].([]any) {
			e := raw.(map[string]any)
			if e["source_id"] == check.ID {
				foundCheck, eligible = true, e["eligible"] == true
			}
		}
		for _, raw := range result["recommendations"].([]any) {
			if raw.(map[string]any)["kind"] == "assisted_needs_independent_check" {
				assisted = true
			}
		}
		if foundCheck != wantCheck || eligible != wantEligible || assisted != wantAssisted {
			t.Fatalf("eligibility mismatch: check=%v eligible=%v assisted=%v; result=%+v", foundCheck, eligible, assisted, result)
		}
	}
	assert(true, false, true)
	revealed := now.Add(-45 * time.Minute)
	check.RevealedAt = &revealed
	f.exec(`UPDATE priority_learning_documents SET payload=$2 WHERE id=$1`, check.ID, notebookValue(check))
	assert(false, true, true)
	check.RevealedAt = nil
	check.Submission.Independent = false
	f.exec(`UPDATE priority_learning_documents SET payload=$2 WHERE id=$1`, check.ID, notebookValue(check))
	assert(false, true, true)
	check.Submission.Independent = true
	f.exec(`UPDATE priority_learning_documents SET payload=$2 WHERE id=$1`, check.ID, notebookValue(check))
	set, item := uuid.New(), uuid.New()
	f.exec(`INSERT INTO practice_sets(id,user_id,source,status,total_count,subject_id,created_at)
			VALUES($1,$2,'MANUAL','FINISHED',1,$3,$4)`, set, f.owner, f.subject, now.Add(-time.Hour))
	f.exec(`INSERT INTO practice_items(id,set_id,problem_id,mistake_id,seq) VALUES($1,$2,$3,$4,1)`, item, set, problem, f.mistake)
	assert(false, true, true)
	f.exec(`UPDATE generated_problems SET status='REMOVED' WHERE id=$1`, problem)
	assert(false, true, false)
	f.exec(`DELETE FROM learning_coordination WHERE user_id=$1 AND work_id=$2`, f.owner, companion["id"])
	f.exec(`INSERT INTO learning_coordination_archives(user_id,id,snapshot) VALUES($1,$2,$3)`,
		f.owner, uuid.New(), notebookValue(map[string]any{"kind": "companion", "work_id": companion["id"], "payload": map[string]any{}}))
	result := read()
	foundRestored := false
	for _, raw := range result["evidence"].([]any) {
		e := raw.(map[string]any)
		if e["source_id"] == companion["id"] {
			foundRestored = e["evidence_basis"] == "restored_unverified_assistance" && e["eligible"] == false
		}
	}
	if !foundRestored {
		t.Fatal("restored parent-assisted work promoted to independent evidence")
	}
}
func TestLearningAnalyticsRetentionCleanupSmoke(t *testing.T) {
	f := analyticsFixture(t)
	analyticsEnable(f)
	now := time.Now().UTC()
	f.exec(`INSERT INTO learning_analytics_feedback(id,user_id,recommendation_id,response,created_at)
		SELECT gen_random_uuid(),$1,'expired','dismiss',$2::timestamptz FROM generate_series(1,501)`, f.owner, now.AddDate(0, 0, -91))
	f.exec(`INSERT INTO learning_reports(id,user_id,period,time_zone,window_start,window_end,created_at)
		SELECT gen_random_uuid(),$1,'weekly','UTC',$2::timestamptz-(n*interval '7 days'),
		$2::timestamptz-((n-1)*interval '7 days'),$3::timestamptz FROM generate_series(1,501) n`,
		f.owner, now.AddDate(0, 0, -100), now.AddDate(0, 0, -91))
	list := f.must(f.ctx(f.owner), "learning.report.list", map[string]any{})
	if len(list["items"].([]any)) != 0 {
		t.Fatal("expired reports exported")
	}

	if err := RunLearningReports(context.Background(), f.pool, now); err != nil {
		t.Fatal(err)
	}
	if analyticsCount(t, f, "learning_reports") != 1 || analyticsCount(t, f, "learning_analytics_feedback") != 1 {
		t.Fatal("retention cleanup not bounded to 500 rows")
	}
	if err := RunLearningReports(context.Background(), f.pool, now); err != nil {
		t.Fatal(err)
	}
	if analyticsCount(t, f, "learning_reports") != 0 || analyticsCount(t, f, "learning_analytics_feedback") != 0 {
		t.Fatal("retention cleanup failed")
	}
}

func TestLearningAnalyticsHardPurgeCascadeSmoke(t *testing.T) {
	f := analyticsFixture(t)
	uid, report := uuid.New(), uuid.New()
	t.Cleanup(func() { f.exec(`DELETE FROM users WHERE id=$1`, uid) })
	f.exec(`INSERT INTO users(id) VALUES($1)`, uid)
	f.exec(`INSERT INTO learning_analytics_preferences(user_id,enabled,revision) VALUES($1,true,1)`, uid)
	f.exec(`INSERT INTO learning_report_subscriptions(user_id,weekly,revision) VALUES($1,true,1)`, uid)
	f.exec(`INSERT INTO learning_reports(id,user_id,period,time_zone,window_start,window_end)
		VALUES($1,$2,'weekly','UTC',now()-interval '7 days',now())`, report, uid)
	f.exec(`INSERT INTO learning_report_notifications(report_id,user_id,deliver_after) VALUES($1,$2,now())`, report, uid)
	f.exec(`INSERT INTO learning_analytics_feedback(id,user_id,recommendation_id,response) VALUES($1,$2,'purge-fixture','dismiss')`, uuid.New(), uid)
	f.exec(`DELETE FROM users WHERE id=$1`, uid)
	for _, table := range []string{"learning_analytics_preferences", "learning_report_subscriptions", "learning_reports", "learning_report_notifications", "learning_analytics_feedback"} {
		var count int
		if err := f.pool.QueryRow(context.Background(), `SELECT count(*) FROM `+table+` WHERE user_id=$1`, uid).Scan(&count); err != nil || count != 0 {
			t.Fatalf("hard purge retained %s rows=%d err=%v", table, count, err)
		}
	}
}

func TestLearningAnalyticsWithdrawalInvalidatesUnwrittenSubscriptionSmoke(t *testing.T) {
	f := analyticsFixture(t)
	ctx := f.ctx(f.owner)
	analyticsEnable(f)
	before := f.must(ctx, "learning.report.subscription.get", map[string]any{})
	if before["revision"] != float64(0) {
		t.Fatal("fresh subscription is not revision zero")
	}
	f.must(ctx, "learning.analytics.delete", map[string]any{})
	f.must(ctx, "learning.analytics.preferences.update", map[string]any{"enabled": true, "expected_revision": 2})
	delayed := map[string]any{"weekly": true, "monthly": false, "time_zone": "UTC", "expected_revision": 0}
	if _, err := f.call(ctx, "learning.report.subscription.update", delayed); status.Code(err) != codes.Aborted {
		t.Fatalf("previously unwritten revision0 subscription replayed after withdrawal: %v", err)
	}
	after := f.must(ctx, "learning.report.subscription.get", map[string]any{})
	if after["revision"].(float64) < 1 || after["weekly"] != false {
		t.Fatalf("withdrawal omitted subscription tombstone: %+v", after)
	}
}

func TestLearningAnalyticsSoftDeleteInvalidatesUnwrittenPreferencesSmoke(t *testing.T) {
	f := analyticsFixture(t)
	ctx := f.ctx(f.owner)
	before := f.must(ctx, "learning.analytics.preferences.get", map[string]any{})
	if before["revision"] != float64(0) {
		t.Fatal("fresh preferences are not revision zero")
	}
	f.exec(`UPDATE users SET deleted_at=clock_timestamp() WHERE id=$1`, f.owner)
	f.exec(`UPDATE users SET deleted_at=NULL WHERE id=$1`, f.owner)
	if _, err := f.call(ctx, "learning.analytics.preferences.update", map[string]any{"enabled": true, "expected_revision": 0}); status.Code(err) != codes.Aborted {
		t.Fatalf("unwritten preference replay reactivated after soft-delete/restore: %v", err)
	}
	after := f.must(ctx, "learning.analytics.preferences.get", map[string]any{})
	if after["enabled"] != false || after["revision"].(float64) < 1 {
		t.Fatalf("soft-delete omitted consent tombstone: %+v", after)
	}
}
