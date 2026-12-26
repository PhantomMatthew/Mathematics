package server

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/status"
)

type coordinationFixture struct {
	t                                                     *testing.T
	pool                                                  *pgxpool.Pool
	s                                                     *MistakeServer
	owner, parent, teacher, stranger, org, class, mistake uuid.UUID
	subject                                               int16
}

func newCoordinationFixture(t *testing.T) *coordinationFixture {
	t.Helper()
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	pool, err := pgxpool.New(context.Background(), dsn)
	if err != nil {
		t.Fatal(err)
	}
	f := &coordinationFixture{t: t, pool: pool, s: NewMistakeServer(pool), owner: uuid.New(), parent: uuid.New(), teacher: uuid.New(), stranger: uuid.New(), org: uuid.New(), class: uuid.New(), mistake: uuid.New()}
	t.Cleanup(func() {
		for _, q := range []string{`DELETE FROM family_relationships WHERE parent_id=$1`, `DELETE FROM family_profiles WHERE user_id=$1`} {
			if _, err := pool.Exec(context.Background(), q, f.parent); err != nil {
				t.Error(err)
			}
		}
		for _, uid := range []uuid.UUID{f.owner, f.parent, f.teacher, f.stranger} {
			for _, table := range []string{"learning_coordination_archives", "learning_coordination", "notebook_study_plans", "priority_learning_documents", "review_logs", "review_plans", "mistake_attempts", "mistake_learning_records"} {
				if _, err := pool.Exec(context.Background(), "DELETE FROM "+table+" WHERE user_id=$1", uid); err != nil {
					t.Error(err)
				}
			}
		}
		if _, err := pool.Exec(context.Background(), `DELETE FROM orgs WHERE id=$1`, f.org); err != nil {
			t.Error(err)
		}
		for _, uid := range []uuid.UUID{f.owner, f.parent, f.teacher, f.stranger} {
			for _, q := range []string{`DELETE FROM practice_attempts WHERE user_id=$1`, `DELETE FROM practice_items WHERE set_id IN (SELECT id FROM practice_sets WHERE user_id=$1)`,
				`DELETE FROM generated_problems WHERE user_id=$1`, `DELETE FROM generation_tasks WHERE user_id=$1`,
				`DELETE FROM practice_sets WHERE user_id=$1`, `DELETE FROM mistakes WHERE user_id=$1`, `DELETE FROM users WHERE id=$1`} {
				if _, err := pool.Exec(context.Background(), q, uid); err != nil {
					t.Error(err)
				}
			}
		}
		if _, err := pool.Exec(context.Background(), `DELETE FROM subjects WHERE id=$1`, f.subject); err != nil {
			t.Error(err)
		}
		pool.Close()
	})
	for _, id := range []uuid.UUID{f.owner, f.parent, f.teacher, f.stranger} {
		f.exec(`INSERT INTO users(id,grade) VALUES($1,5)`, id)
	}
	f.exec(`INSERT INTO family_profiles(tenant_id,user_id,display_name) VALUES('default',$1,'Parent')`, f.parent)
	f.exec(`INSERT INTO family_relationships(tenant_id,parent_id,child_id,relationship,managed_child,verification,granted_scopes)
		VALUES('default',$1,$2,'parent',true,'self_declared',ARRAY['manage_plans','read_progress','read_feedback','companion_work'])`, f.parent, f.owner)
	err = pool.QueryRow(context.Background(), `INSERT INTO subjects(id,name) SELECT n::smallint,$1 FROM generate_series(30000,30999) n
		WHERE NOT EXISTS(SELECT 1 FROM subjects WHERE id=n) ORDER BY n LIMIT 1 RETURNING id`, "coord-"+f.owner.String()[:8]).Scan(&f.subject)
	if err != nil {
		t.Fatal(err)
	}
	f.exec(`INSERT INTO mistakes(id,user_id,subject_id,content) VALUES($1,$2,$3,'{"stem_text":"private","answer":"PRIVATE_ANSWER"}')`, f.mistake, f.owner, f.subject)
	f.exec(`INSERT INTO orgs(id,name,created_by) VALUES($1,'Coordination',$2)`, f.org, f.teacher)
	f.exec(`INSERT INTO classes(id,org_id,name,created_by,subject_id) VALUES($1,$2,'Class',$3,$4)`, f.class, f.org, f.teacher, f.subject)
	f.exec(`INSERT INTO org_members(org_id,user_id,role) VALUES($1,$2,'TEACHER'),($1,$3,'STUDENT')`, f.org, f.teacher, f.owner)
	f.exec(`INSERT INTO class_members(class_id,org_id,user_id,role,stats_consent_at) VALUES($1,$2,$3,'TEACHER',NULL),($1,$2,$4,'STUDENT',now())`, f.class, f.org, f.teacher, f.owner)
	return f
}
func (f *coordinationFixture) exec(q string, args ...any) {
	f.t.Helper()
	if _, err := f.pool.Exec(context.Background(), q, args...); err != nil {
		f.t.Fatalf("SQL: %v", err)
	}
}
func (f *coordinationFixture) ctx(uid uuid.UUID) context.Context {
	return auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uid, Type: auth.TokenAccess})
}
func (f *coordinationFixture) delegate(permission string) context.Context {
	ctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: f.owner, Type: auth.TokenInternal, Service: "gateway-family"})
	return metadata.NewIncomingContext(ctx, metadata.Pairs("x-family-actor-id", f.parent.String()))
}
func (f *coordinationFixture) call(ctx context.Context, op string, input any) (map[string]any, error) {
	r, err := f.s.Notebook(ctx, &mistakev1.NotebookRequest{Operation: op, Payload: notebookValue(input)})
	if err != nil {
		return nil, err
	}
	var result map[string]any
	if err := json.Unmarshal(r.Payload, &result); err != nil {
		f.t.Fatal(err)
	}
	return result, nil
}
func (f *coordinationFixture) must(ctx context.Context, op string, input any) map[string]any {
	f.t.Helper()
	r, err := f.call(ctx, op, input)
	if err != nil {
		f.t.Fatalf("%s: %v", op, err)
	}
	return r
}
func (f *coordinationFixture) work() string {
	id := uuid.NewString()
	f.must(f.ctx(f.owner), "work.create", map[string]any{"id": id, "mistake_id": f.mistake, "answer": "PRIVATE_WORK_ANSWER", "status": "answered", "independent": true, "steps": []any{map[string]any{"id": uuid.NewString(), "text": "PRIVATE_STEP"}}})
	return id
}
func (f *coordinationFixture) settings(name string) map[string]any {
	return map[string]any{"name": name, "exam_date": time.Now().UTC().AddDate(0, 0, 7).Format("2006-01-02"), "time_zone": "UTC", "minutes_per_day": 30}
}

func TestLearningProposalCoordinationSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := f.ctx(f.owner)
	id := uuid.NewString()
	request := map[string]any{"id": id, "settings": f.settings("Parent suggestion"), "note": "Try this"}
	created := f.must(f.delegate("propose_plan"), "learning.plan-proposal.create", request)
	if created["actor_id"] != f.parent.String() {
		t.Fatalf("actor attribution %+v", created)
	}
	replay := f.must(f.delegate("propose_plan"), "learning.plan-proposal.create", request)
	if replay["updated_at"] != created["updated_at"] {
		t.Fatal("create retry changed version")
	}
	response := map[string]any{"id": id, "decision": "accept", "base_updated_at": created["updated_at"]}
	if _, err := f.call(f.delegate("propose_plan"), "learning.plan-proposal.respond", response); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("parent accepted plan: %v", err)
	}
	if _, err := f.call(f.ctx(f.stranger), "learning.plan-proposal.respond", response); status.Code(err) != codes.NotFound {
		t.Fatalf("foreign response: %v", err)
	}
	accepted := f.must(ctx, "learning.plan-proposal.respond", response)
	repeated := f.must(ctx, "learning.plan-proposal.respond", response)
	if string(notebookValue(accepted)) != string(notebookValue(repeated)) {
		t.Fatal("response retry changed receipt")
	}
	f.must(ctx, "study.plan.complete", map[string]any{"id": id, "task_id": f.mistake, "completed": true})
	// A later completion must not change immutable create retries.
	createPlan := f.settings("Parent suggestion")
	createPlan["id"] = id
	f.must(ctx, "study.plan.create", createPlan)
	plan := f.must(ctx, "study.plan.get", map[string]any{"id": id})
	adjustID := uuid.NewString()
	adjust := f.must(ctx, "learning.plan-proposal.create", map[string]any{"id": adjustID, "plan_id": id, "base_updated_at": plan["updated_at"], "settings": f.settings("Adjusted")})
	f.must(ctx, "learning.plan-proposal.respond", map[string]any{"id": adjustID, "decision": "accept", "base_updated_at": adjust["updated_at"]})
	plan = f.must(ctx, "study.plan.get", map[string]any{"id": id})
	tasks := plan["tasks"].([]any)
	if len(tasks) != 1 || tasks[0].(map[string]any)["status"] != "done" {
		t.Fatalf("completed history lost: %+v", plan)
	}
	// Same lost-ack creation still works after settings were adjusted.
	retried := f.must(ctx, "study.plan.create", createPlan)
	if retried["name"] != "Adjusted" {
		t.Fatalf("create replay rewound settings: %+v", retried)
	}
	staleID := uuid.NewString()
	stale := f.must(ctx, "learning.plan-proposal.create", map[string]any{"id": staleID, "plan_id": id, "base_updated_at": plan["updated_at"], "settings": f.settings("Stale")})
	f.must(ctx, "study.plan.complete", map[string]any{"id": id, "task_id": f.mistake, "completed": false})
	if _, err := f.call(ctx, "learning.plan-proposal.respond", map[string]any{"id": staleID, "decision": "accept", "base_updated_at": stale["updated_at"]}); status.Code(err) != codes.Aborted {
		t.Fatalf("stale revision accepted: %v", err)
	}
	f.must(ctx, "learning.plan-proposal.respond", map[string]any{"id": staleID, "decision": "reject", "base_updated_at": stale["updated_at"]})
	// Forged actor JSON is rejected rather than used as provenance.
	if _, err := f.call(ctx, "learning.plan-proposal.create", map[string]any{"id": uuid.NewString(), "settings": f.settings("x"), "actor_id": f.parent}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("forged actor JSON: %v", err)
	}
}

func TestLearningCompanionAndTeacherSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := f.ctx(f.owner)
	companion := map[string]any{"id": uuid.NewString(), "mistake_id": f.mistake, "answer": "PRIVATE_COMPANION_ANSWER", "status": "answered", "confidence": 90, "assistance": "none", "learner_participated": true}
	if _, err := f.call(ctx, "learning.companion.create", companion); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("owner forged companion: %v", err)
	}
	f.exec(`UPDATE family_relationships SET granted_scopes=ARRAY['read_progress'] WHERE parent_id=$1`, f.parent)
	if _, err := f.call(f.delegate("companion_work"), "learning.companion.create", companion); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("missing companion scope bypass: %v", err)
	}
	f.exec(`UPDATE family_relationships SET granted_scopes=ARRAY['manage_plans','read_progress','read_feedback','companion_work'] WHERE parent_id=$1`, f.parent)
	receipt := f.must(f.delegate("companion_work"), "learning.companion.create", companion)
	if receipt["independent"] != false || receipt["eligible"] != false || strings.Contains(string(notebookValue(receipt)), "PRIVATE_") {
		t.Fatalf("unsafe companion receipt: %+v", receipt)
	}
	f.must(f.delegate("companion_work"), "learning.companion.create", companion)
	progress := f.must(ctx, "learning.progress.get", map[string]any{"days": 7})
	if progress["subjects"].([]any)[0].(map[string]any)["parent_assisted"] != float64(1) {
		t.Fatalf("companion mislabelled as independent: %+v", progress)
	}
	work := f.must(ctx, "work.get", map[string]any{"id": companion["id"]})
	if work["independent"] != false || len(work["coordination_history"].([]any)) != 1 {
		t.Fatalf("missing companion attribution: %+v", work)
	}
	if _, err := f.call(ctx, "work.create", map[string]any{"id": companion["id"], "mistake_id": f.mistake, "answer": "PRIVATE_COMPANION_ANSWER", "status": "answered", "confidence": 90, "independent": true}); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("companion converted independent: %v", err)
	}
	id := f.work()
	shareID := uuid.NewString()
	share := map[string]any{"id": shareID, "work_id": id, "teacher_id": f.teacher, "class_id": f.class}
	if _, err := f.call(ctx, "learning.teacher-share.create", map[string]any{"id": uuid.NewString(), "work_id": id, "teacher_id": f.stranger, "class_id": f.class}); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("nonteacher granted access: %v", err)
	}
	f.must(ctx, "learning.teacher-share.create", share)
	if _, err := f.call(f.ctx(f.stranger), "learning.teacher-review.get", map[string]any{"id": shareID}); status.Code(err) != codes.NotFound {
		t.Fatalf("global teacher access: %v", err)
	}
	selected := f.must(f.ctx(f.teacher), "learning.teacher-review.get", map[string]any{"id": shareID})
	if !strings.Contains(string(notebookValue(selected)), "PRIVATE_WORK_ANSWER") || strings.Contains(string(notebookValue(selected)), "PRIVATE_COMPANION_ANSWER") {
		t.Fatalf("selected work scope: %+v", selected)
	}
	feedbackID := uuid.NewString()
	feedback := map[string]any{"id": shareID, "feedback_id": feedbackID, "comment": "Explain your first step", "max_score": 5, "earned_score": 3}
	f.must(f.ctx(f.teacher), "learning.teacher-review.submit", feedback)
	changed := map[string]any{"id": shareID, "feedback_id": feedbackID, "comment": "Changed after immutable submit"}
	if _, err := f.call(f.ctx(f.teacher), "learning.teacher-review.submit", changed); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("lost teacher attempt overwritten: %v", err)
	}
	if _, err := f.call(ctx, "work.feedback", map[string]any{"id": id, "feedback_id": uuid.NewString(), "step_id": f.must(ctx, "work.get", map[string]any{"id": id})["steps"].([]any)[0].(map[string]any)["id"],
		"comment": "forged", "source": "teacher_review"}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("owner forged authenticated source: %v", err)
	}
	f.must(f.ctx(f.teacher), "learning.teacher-review.submit", feedback)
	summary := f.must(f.delegate("read_feedback"), "learning.feedback.list", map[string]any{})
	if strings.Contains(string(notebookValue(summary)), "PRIVATE_") {
		t.Fatalf("family feedback leaked work: %+v", summary)
	}
	items := summary["items"].([]any)
	if len(items) != 1 || items[0].(map[string]any)["source"] != "teacher_review" || items[0].(map[string]any)["author_id"] != f.teacher.String() {
		t.Fatalf("teacher provenance %+v", summary)
	}
	f.must(ctx, "learning.teacher-review.dispute", map[string]any{"id": id, "request_id": uuid.NewString(), "feedback_id": feedbackID, "reason": "Please recheck my method"})
	disputed := f.must(f.ctx(f.teacher), "learning.teacher-review.get", map[string]any{"id": shareID})
	if len(disputed["review_requests"].([]any)) != 1 {
		t.Fatal("teacher could not see learner dispute")
	}
	f.exec(`UPDATE class_members SET suspended_at=now() WHERE class_id=$1 AND user_id=$2`, f.class, f.owner)
	if _, err := f.call(f.ctx(f.teacher), "learning.teacher-review.get", map[string]any{"id": shareID}); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("suspended consent bypass: %v", err)
	}
	list := f.must(f.ctx(f.teacher), "learning.teacher-review.list", map[string]any{})
	if len(list["items"].([]any)) != 0 {
		t.Fatal("suspended learner visible")
	}
	f.exec(`UPDATE class_members SET suspended_at=NULL WHERE class_id=$1 AND user_id=$2`, f.class, f.owner)
	f.must(ctx, "learning.teacher-share.revoke", map[string]any{"id": shareID})
	if _, err := f.call(f.ctx(f.teacher), "learning.teacher-review.submit", feedback); status.Code(err) != codes.NotFound {
		t.Fatalf("revoked replay allowed: %v", err)
	}
	f.must(ctx, "learning.teacher-share.create", share)
	if _, err := f.call(f.ctx(f.teacher), "learning.teacher-review.get", map[string]any{"id": shareID}); status.Code(err) != codes.NotFound {
		t.Fatalf("create replay reopened revoked share: %v", err)
	}
	if _, err := f.call(ctx, "learning.teacher-review.submit", feedback); status.Code(err) != codes.NotFound {
		t.Fatalf("owner forged teacher provenance: %v", err)
	}
	backup := f.must(ctx, "backup.export", map[string]any{})
	if len(backup["coordination_audit"].([]any)) < 4 {
		t.Fatalf("coordination audit missing: %+v", backup)
	}
	f.must(ctx, "backup.restore", backup)
	// Imported audit remains inert after live grants and authenticated records disappear.
	f.exec(`DELETE FROM learning_coordination WHERE user_id=$1`, f.owner)
	f.must(ctx, "backup.restore", backup)
	if _, err := f.call(f.ctx(f.teacher), "learning.teacher-review.get", map[string]any{"id": shareID}); status.Code(err) != codes.NotFound {
		t.Fatalf("backup restored live grant: %v", err)
	}
	restored := f.must(ctx, "work.get", map[string]any{"id": id})
	if len(restored["restored_coordination_audit"].([]any)) == 0 {
		t.Fatal("portable unverified audit disappeared")
	}
}

func TestLearningDailyProgressSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := f.ctx(f.owner)
	other := uuid.New()
	f.exec(`INSERT INTO mistakes(id,user_id,subject_id,content) VALUES($1,$2,$3,'{}')`, other, f.owner, f.subject)
	f.exec(`INSERT INTO review_plans(id,user_id,mistake_id,next_review_at) VALUES($1,$2,$3,'2026-03-09T03:59:59Z'),($4,$2,$5,'2026-03-09T04:00:00Z')`, uuid.New(), f.owner, f.mistake, uuid.New(), other)
	plan := f.settings("Overlap")
	plan["id"] = uuid.NewString()
	p := f.must(ctx, "study.plan.create", plan)
	f.exec(`UPDATE notebook_study_plans SET payload=jsonb_set(jsonb_set(payload,'{time_zone}','"Asia/Shanghai"'::jsonb),'{tasks}',
		(SELECT jsonb_agg(t || '{"date":"2026-03-09"}'::jsonb) FROM jsonb_array_elements(payload->'tasks') t)) WHERE id=$1`, p["id"])
	ready := uuid.New()
	f.exec(`INSERT INTO practice_sets(id,user_id,title,source,status,total_count,subject_id) VALUES($1,$2,'Real practice','MANUAL','READY',2,$3)`, ready, f.owner, f.subject)
	checkID := uuid.New()
	f.exec(`INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'check',$3)`, checkID, f.owner,
		notebookValue(map[string]any{"id": checkID, "mistake_id": f.mistake, "kind": "delayed", "delay_days": 7, "problem_id": uuid.New(), "problem": map[string]any{"stem_text": "check"}, "expected_answer": "PRIVATE_EXPECTED", "available_at": "2026-03-09T03:59:59Z", "created_at": "2026-03-01T00:00:00Z"}))
	daily := f.must(ctx, "learning.daily.get", map[string]any{"date": "2026-03-08", "time_zone": "America/New_York", "minutes": 5})
	tasks := append(daily["tasks"].([]any), daily["overflow"].([]any)...)
	reviews, studies, practices, checks := 0, 0, 0, 0
	for _, raw := range tasks {
		task := raw.(map[string]any)
		switch task["kind"] {
		case "review":
			reviews++
			if task["resource_id"] == other.String() {
				t.Fatal("next local day review included")
			}
		case "study":
			studies++
		case "practice":
			practices++
		case "self_check":
			checks++
		}
	}
	if reviews != 1 || studies != 1 || practices != 1 || checks != 1 {
		t.Fatalf("daily due/dedup %+v", daily)
	}
	if daily["scheduled_minutes"] != float64(5) {
		t.Fatalf("budget %+v", daily)
	}
	if strings.Contains(string(notebookValue(daily)), "PRIVATE_EXPECTED") {
		t.Fatal("daily leaked answer")
	}
	foreign := f.must(f.ctx(f.stranger), "learning.daily.get", map[string]any{"date": "2026-03-08", "time_zone": "America/New_York"})
	if len(foreign["tasks"].([]any)) != 0 || len(foreign["overflow"].([]any)) != 0 {
		t.Fatalf("cross account daily: %+v", foreign)
	}
	f.must(ctx, "attempt.create", map[string]any{"id": f.mistake, "attempt_id": uuid.NewString(), "kind": "redo", "answer": "PRIVATE_ATTEMPT", "independent": true, "is_correct": false})
	f.work()
	for _, op := range []string{"learning.progress.get", "learning.diagnosis.get"} {
		report := f.must(ctx, op, map[string]any{"days": 7})
		if strings.Contains(string(notebookValue(report)), "PRIVATE_") {
			t.Fatalf("progress leaked private answer: %+v", report)
		}
		if len(report["subjects"].([]any)) != 1 || len(report["daily_trends"].([]any)) != 7 {
			t.Fatalf("report aggregate %+v", report)
		}
		f.must(ctx, op, map[string]any{"days": 30, "subject_id": f.subject})
	}
	if _, err := f.call(ctx, "learning.daily.get", map[string]any{"date": "2026-03-08", "time_zone": "UTC", "minutes": 0}); status.Code(err) != codes.InvalidArgument {
		t.Fatalf("explicit zero budget accepted: %v", err)
	}
}

func TestLearningClassAssignmentGuardsSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := f.ctx(f.owner)
	var kp int64
	if err := f.pool.QueryRow(context.Background(), `INSERT INTO knowledge_points(subject_id,name,level,code)
		VALUES($1,'Class assignment knowledge',3,$2) RETURNING id`, f.subject, "class-"+f.owner.String()).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	set, assignment := uuid.New(), uuid.New()
	f.exec(`INSERT INTO practice_sets(id,user_id,title,source,status,total_count,subject_id) VALUES($1,$2,'Class practice','KP','READY',2,$3)`, set, f.owner, f.subject)
	f.exec(`INSERT INTO assignments(id,class_id,org_id,title,kp_id,created_by,due_at) VALUES($1,$2,$3,'Future real assignment',$4,$5,now()+interval '10 days')`, assignment, f.class, f.org, kp, f.teacher)
	f.exec(`INSERT INTO assignment_students(assignment_id,user_id,practice_set_id,status) VALUES($1,$2,$3,'ASSIGNED')`, assignment, f.owner, set)
	t.Cleanup(func() {
		f.exec(`DELETE FROM assignments WHERE id=$1`, assignment)
		f.exec(`DELETE FROM knowledge_points WHERE id=$1`, kp)
	})
	dailyInput := map[string]any{"date": time.Now().UTC().Format("2006-01-02"), "time_zone": "UTC", "minutes": 240}
	count := func() int {
		daily := f.must(ctx, "learning.daily.get", dailyInput)
		return len(daily["tasks"].([]any)) + len(daily["overflow"].([]any))
	}
	if count() != 1 {
		t.Fatal("real active future assignment was not actionable or duplicated")
	}
	for _, tt := range []struct {
		disable, enable string
		args            []any
	}{
		{`UPDATE assignments SET withdrawn_at=now() WHERE id=$1`, `UPDATE assignments SET withdrawn_at=NULL WHERE id=$1`, []any{assignment}},
		{`UPDATE assignment_students SET suspended_at=now() WHERE assignment_id=$1`, `UPDATE assignment_students SET suspended_at=NULL WHERE assignment_id=$1`, []any{assignment}},
		{`UPDATE classes SET archived_at=now() WHERE id=$1`, `UPDATE classes SET archived_at=NULL WHERE id=$1`, []any{f.class}},
		{`UPDATE orgs SET deleted_at=now() WHERE id=$1`, `UPDATE orgs SET deleted_at=NULL WHERE id=$1`, []any{f.org}},
		{`UPDATE class_members SET suspended_at=now() WHERE class_id=$1 AND user_id=$2`, `UPDATE class_members SET suspended_at=NULL WHERE class_id=$1 AND user_id=$2`, []any{f.class, f.owner}},
		{`UPDATE org_members SET suspended_at=now() WHERE org_id=$1 AND user_id=$2`, `UPDATE org_members SET suspended_at=NULL WHERE org_id=$1 AND user_id=$2`, []any{f.org, f.owner}},
	} {
		f.exec(tt.disable, tt.args...)
		if count() != 0 {
			t.Fatalf("inactive class assignment leaked: %s", tt.disable)
		}
		f.exec(tt.enable, tt.args...)
	}
	f.exec(`DELETE FROM class_members WHERE class_id=$1 AND user_id=$2`, f.class, f.owner)
	if count() != 0 {
		t.Fatal("departed learner assignment reappeared as generic practice")
	}
}

func TestLearningObjectiveAndCrossSubjectProgressSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := f.ctx(f.owner)
	var sid int16
	if err := f.pool.QueryRow(context.Background(), `SELECT id FROM subjects WHERE id<>$1 ORDER BY id LIMIT 1`, f.subject).Scan(&sid); err != nil {
		t.Fatal(err)
	}
	other := uuid.New()
	f.exec(`INSERT INTO mistakes(id,user_id,subject_id,content) VALUES($1,$2,$3,'{}')`, other, f.owner, sid)
	task, problem, set, item := uuid.New(), uuid.New(), uuid.New(), uuid.New()
	f.exec(`INSERT INTO generation_tasks(id,user_id,mistake_id,gen_type) VALUES($1,$2,$3,'VARIANT')`, task, f.owner, f.mistake)
	f.exec(`INSERT INTO generated_problems(id,task_id,user_id,mistake_id,content,status,verify_method) VALUES($1,$2,$3,$4,'{"stem_text":"independent question","answer":"2"}','ACTIVE','CROSS_MODEL')`, problem, task, f.owner, f.mistake)
	f.exec(`INSERT INTO practice_sets(id,user_id,source,status,total_count,subject_id) VALUES($1,$2,'MANUAL','FINISHED',1,$3)`, set, f.owner, f.subject)
	f.exec(`INSERT INTO practice_items(id,set_id,problem_id,mistake_id,seq) VALUES($1,$2,$3,$4,1)`, item, set, problem, f.mistake)
	f.exec(`INSERT INTO practice_attempts(id,item_id,problem_id,user_id,user_answer,is_correct,graded_by) VALUES($1,$2,$3,$4,'PRIVATE_ANSWER',true,'AUTO')`, uuid.New(), item, problem, f.owner)
	now := time.Now().UTC()
	check := evidenceCheck{ID: uuid.NewString(), MistakeID: f.mistake.String(), Kind: "transfer", ProblemID: problem.String(), Problem: evidenceProblem{StemText: "independent question"},
		ExpectedAnswer: "2", CreatedAt: now.Add(-time.Hour), AvailableAt: now.Add(-time.Minute),
		Submission: &evidenceSubmission{SubmissionID: uuid.NewString(), Answer: "2", Independent: true, GradedBy: "objective", Eligible: true, IsCorrect: func() *bool { v := true; return &v }(), SubmittedAt: now}}
	f.exec(`INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'check',$3)`, check.ID, f.owner, notebookValue(check))
	report := f.must(ctx, "learning.progress.get", map[string]any{"days": 7})
	if len(report["subjects"].([]any)) != 2 {
		t.Fatalf("unattempted second subject missing: %+v", report)
	}
	foundObjective, foundExcluded := false, false
	for _, v := range report["completed"].([]any) {
		m := v.(map[string]any)
		if m["kind"] == "practice" && m["evidence_basis"] == "objective" {
			foundObjective = true
		}
		if m["kind"] == "self_check" && m["evidence_basis"] == "self_check" {
			foundExcluded = true
		}
		if m["kind"] == "self_check" && m["evidence_basis"] == "objective_self_check" {
			t.Fatal("exposed question fabricated independent evidence")
		}
	}
	if !foundObjective || !foundExcluded {
		t.Fatalf("evidence labels wrong: %+v", report)
	}
	filtered := f.must(ctx, "learning.progress.get", map[string]any{"days": 7, "subject_id": sid})
	if len(filtered["subjects"].([]any)) != 1 || filtered["subjects"].([]any)[0].(map[string]any)["mistake_count"] != float64(1) {
		t.Fatalf("subject filter leaked data: %+v", filtered)
	}
}

func TestLearningDelegatedStudyPlanBaselineSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	parent := f.delegate("manage_plans")
	request := f.settings("Existing parent plan creation")
	request["id"] = uuid.NewString()
	created := f.must(parent, "study.plan.create", request)
	retried := f.must(parent, "study.plan.create", request)
	if created["id"] != retried["id"] || created["created_at"] != retried["created_at"] {
		t.Fatal("delegated creation replay changed identity")
	}
	list := f.must(parent, "study.plan.list", map[string]any{})
	if len(list["items"].([]any)) != 1 {
		t.Fatalf("delegated create/list duplicated plan: %+v", list)
	}
	f.must(parent, "study.plan.get", map[string]any{"id": created["id"]})
	if _, err := f.call(parent, "study.plan.complete", map[string]any{"id": created["id"], "task_id": f.mistake, "completed": true}); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("parent completed learner task: %v", err)
	}
	if _, err := f.call(parent, "study.plan.delete", map[string]any{"id": created["id"]}); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("parent deleted learner plan: %v", err)
	}
	owner := f.ctx(f.owner)
	proposal := f.must(parent, "learning.plan-proposal.create", map[string]any{"id": uuid.NewString(), "settings": f.settings("Owner decision")})
	if _, err := f.call(parent, "learning.plan-proposal.respond", map[string]any{"id": proposal["id"], "decision": "accept", "base_updated_at": proposal["updated_at"]}); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("parent accepted learner proposal: %v", err)
	}
	f.exec(`UPDATE family_relationships SET granted_scopes=ARRAY['read_progress'] WHERE parent_id=$1`, f.parent)
	for _, op := range []string{"study.plan.create", "study.plan.list", "study.plan.get"} {
		input := map[string]any{"id": created["id"]}
		if op == "study.plan.create" {
			input = request
		} else if op == "study.plan.list" {
			input = map[string]any{}
		}
		if _, err := f.call(parent, op, input); status.Code(err) != codes.PermissionDenied {
			t.Fatalf("%s bypassed revoked manage_plans: %v", op, err)
		}
	}
	f.must(owner, "study.plan.complete", map[string]any{"id": created["id"], "task_id": f.mistake, "completed": true})
}

func TestLearningCoordinationDeletionSmoke(t *testing.T) {
	f := newCoordinationFixture(t)
	ctx := f.ctx(f.owner)
	work, shareID, feedbackID := f.work(), uuid.NewString(), uuid.NewString()
	f.must(ctx, "learning.teacher-share.create", map[string]any{"id": shareID, "work_id": work, "teacher_id": f.teacher, "class_id": f.class})
	f.must(f.ctx(f.teacher), "learning.teacher-review.submit", map[string]any{"id": shareID, "feedback_id": feedbackID, "comment": "Human feedback retained by learner"})
	f.exec(`DELETE FROM classes WHERE id=$1`, f.class)
	if _, err := f.call(f.ctx(f.teacher), "learning.teacher-review.get", map[string]any{"id": shareID}); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("deleted class grant remained active: %v", err)
	}
	f.exec(`DELETE FROM users WHERE id=$1`, f.teacher)
	feedback := f.must(ctx, "learning.feedback.list", map[string]any{})
	if len(feedback["items"].([]any)) != 1 {
		t.Fatal("teacher deletion erased learner-owned feedback")
	}
	f.must(ctx, "learning.teacher-review.dispute", map[string]any{"id": work, "request_id": uuid.NewString(), "feedback_id": feedbackID, "reason": "Historical feedback question"})
	f.must(ctx, "learning.plan-proposal.create", map[string]any{"id": uuid.NewString(), "settings": f.settings("Pending")})
	f.exec(`DELETE FROM priority_learning_documents WHERE id=$1`, work)
	f.exec(`DELETE FROM mistakes WHERE user_id=$1`, f.owner)
	f.exec(`DELETE FROM users WHERE id=$1`, f.owner)
	var count int
	if err := f.pool.QueryRow(context.Background(), `SELECT count(*) FROM learning_coordination WHERE user_id=$1`, f.owner).Scan(&count); err != nil || count != 0 {
		t.Fatalf("owner hard purge left coordination records: %d %v", count, err)
	}
}
