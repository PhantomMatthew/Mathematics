package server

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestPriorityEvidenceAndRemediationSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	uid, foreign := uuid.New(), uuid.New()
	mid, taskID := uuid.NewString(), uuid.NewString()
	var sid int16
	if err := pool.QueryRow(ctx, `INSERT INTO subjects(id,name)
		SELECT n::smallint,$1 FROM generate_series(30000,30999) n
		WHERE NOT EXISTS(SELECT 1 FROM subjects WHERE id=n) ORDER BY n LIMIT 1 RETURNING id`,
		"evidence-"+uid.String()[:8]).Scan(&sid); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		for _, sql := range []string{
			"DELETE FROM priority_learning_documents WHERE user_id=$1",
			"DELETE FROM practice_attempts WHERE user_id=$1",
			"DELETE FROM practice_items WHERE set_id IN (SELECT id FROM practice_sets WHERE user_id=$1)",
			"DELETE FROM generated_problems WHERE user_id=$1",
			"DELETE FROM generation_tasks WHERE user_id=$1",
			"DELETE FROM practice_sets WHERE user_id=$1",
			"DELETE FROM mistake_learning_records WHERE user_id=$1",
			"DELETE FROM mistakes WHERE user_id=$1",
			"DELETE FROM users WHERE id=$1",
		} {
			if _, err := pool.Exec(ctx, sql, uid); err != nil {
				t.Error(err)
			}
		}
		_, _ = pool.Exec(ctx, "DELETE FROM users WHERE id=$1", foreign)
		_, _ = pool.Exec(ctx, "DELETE FROM knowledge_edges WHERE from_kp IN (SELECT id FROM knowledge_points WHERE subject_id=$1)", sid)
		_, _ = pool.Exec(ctx, "DELETE FROM knowledge_points WHERE subject_id=$1", sid)
		if _, err := pool.Exec(ctx, "DELETE FROM subjects WHERE id=$1", sid); err != nil {
			t.Error(err)
		}
	})
	for _, id := range []uuid.UUID{uid, foreign} {
		if _, err := pool.Exec(ctx, "INSERT INTO users(id,grade) VALUES($1,6)", id); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := pool.Exec(ctx, `INSERT INTO mistakes(id,user_id,subject_id,content)
		VALUES($1,$2,$3,'{"stem_text":"Original question"}')`, mid, uid, sid); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO generation_tasks(id,user_id,mistake_id,gen_type) VALUES($1,$2,$3,'VARIANT')`,
		taskID, uid, mid); err != nil {
		t.Fatal(err)
	}
	for i, content := range []string{
		`{"stem_text":"Fresh transfer","answer":"1/2","analysis":"Divide equally."}`,
		`{"stem_text":"Fresh delayed","answer":"5","analysis":"Count."}`,
		`{"stem_text":"Fresh revealed","answer":"7"}`,
		`{"stem_text":"Explain a method","answer":"Explain the reasoning."}`,
		`{"stem_text":"Original question","answer":"100"}`,
	} {
		if _, err := pool.Exec(ctx, `INSERT INTO generated_problems(id,task_id,user_id,mistake_id,content,status,verify_method,created_at)
			VALUES($1,$2,$3,$4,$5,'ACTIVE','CROSS_MODEL',now()+($6::int*interval '1 second'))`,
			uuid.New(), taskID, uid, mid, content, i); err != nil {
			t.Fatal(err)
		}
	}
	srv := NewMistakeServer(pool)
	callErr := func(user uuid.UUID, op string, body any) (json.RawMessage, error) {
		raw, _ := json.Marshal(body)
		reply, err := srv.Notebook(auth.ContextWithClaims(ctx, &auth.Claims{UserID: user}),
			&mistakev1.NotebookRequest{Operation: op, Payload: raw})
		if err != nil {
			return nil, err
		}
		return reply.Payload, nil
	}
	call := func(op string, body any) json.RawMessage {
		t.Helper()
		raw, err := callErr(uid, op, body)
		if err != nil {
			t.Fatalf("%s: %v", op, err)
		}
		return raw
	}
	makeCheck := func(kind string) (string, json.RawMessage) {
		t.Helper()
		id := uuid.NewString()
		body := map[string]any{"id": id, "mistake_id": mid, "kind": kind}
		if kind == "delayed" {
			body["delay_days"] = 1
		}
		return id, call("evidence.check.create", body)
	}
	checkID, first := makeCheck("transfer")
	if strings.Contains(string(first), "Divide equally") || strings.Contains(string(first), "expected_answer") {
		t.Fatalf("check leaked answer: %s", first)
	}
	retry := call("evidence.check.create", map[string]any{"id": checkID, "mistake_id": mid, "kind": "transfer"})
	if string(first) != string(retry) {
		t.Fatal("check create retry changed question")
	}
	sub := map[string]any{"id": checkID, "submission_id": uuid.NewString(), "answer": "0.5", "independent": true, "hints_used": false}
	graded := call("evidence.check.submit", sub)
	if !strings.Contains(string(graded), `"eligible":true`) || !strings.Contains(string(graded), `"is_correct":true`) {
		t.Fatalf("independent numeric evidence: %s", graded)
	}
	if replay := call("evidence.check.submit", sub); string(replay) != string(graded) {
		t.Fatal("submission retry duplicated or changed evidence")
	}
	sub["answer"] = "9"
	if _, err := callErr(uid, "evidence.check.submit", sub); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("changed retry accepted: %v", err)
	}
	if _, err := callErr(foreign, "evidence.check.get", map[string]any{"id": checkID}); status.Code(err) != codes.NotFound {
		t.Fatalf("foreign check visible: %v", err)
	}
	delayedID, delayed := makeCheck("delayed")
	if strings.Contains(string(delayed), `"problem":`) {
		t.Fatalf("delayed question exposed early: %s", delayed)
	}
	if _, err := callErr(uid, "evidence.check.reveal", map[string]any{"id": delayedID}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("early reveal accepted: %v", err)
	}
	delayedSub := map[string]any{"id": delayedID, "submission_id": uuid.NewString(), "answer": "5", "independent": true}
	if _, err := callErr(uid, "evidence.check.submit", delayedSub); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("early delayed submission accepted: %v", err)
	}
	if _, err := pool.Exec(ctx, `UPDATE priority_learning_documents
		SET payload=jsonb_set(payload,'{available_at}',to_jsonb(now()-interval '1 day')) WHERE id=$1`, delayedID); err != nil {
		t.Fatal(err)
	}
	call("evidence.check.submit", delayedSub)
	revealedID, _ := makeCheck("transfer")
	revealed := call("evidence.check.reveal", map[string]any{"id": revealedID})
	if !strings.Contains(string(revealed), `"answer":"7"`) {
		t.Fatalf("explicit reveal missing: %s", revealed)
	}
	revealed = call("evidence.check.submit", map[string]any{"id": revealedID, "submission_id": uuid.NewString(), "answer": "7", "independent": true})
	if !strings.Contains(string(revealed), `"eligible":false`) {
		t.Fatalf("revealed answer counted independent: %s", revealed)
	}
	textID, _ := makeCheck("transfer")
	text := call("evidence.check.submit", map[string]any{"id": textID, "submission_id": uuid.NewString(), "answer": "My explanation",
		"independent": true, "self_correct": true})
	if !strings.Contains(string(text), `"graded_by":"self_reported"`) || !strings.Contains(string(text), `"eligible":false`) {
		t.Fatalf("self-report promoted: %s", text)
	}
	pendingID := uuid.NewString()
	if raw := call("evidence.check.create", map[string]any{"id": pendingID, "mistake_id": mid, "kind": "transfer"}); !strings.Contains(string(raw), `"status":"generating"`) || strings.Contains(string(raw), `"problem":`) {
		t.Fatalf("duplicate original or used problem selected instead of requesting fresh generation: %s", raw)
	}
	summary := call("evidence.summary", map[string]any{"id": mid})
	for _, part := range []string{`"transfer_correct":1`, `"delayed_correct":1`, `"self_reported_attempts":1`, `"mastery_changed":false`} {
		if !strings.Contains(string(summary), part) {
			t.Fatalf("summary missing %s: %s", part, summary)
		}
	}
	var firstDoc struct {
		ProblemID string `json:"problem_id"`
	}
	_ = json.Unmarshal(first, &firstDoc)
	if _, err := pool.Exec(ctx, "UPDATE generated_problems SET status='FLAGGED' WHERE id=$1", firstDoc.ProblemID); err != nil {
		t.Fatal(err)
	}
	if raw := call("evidence.summary", map[string]any{"id": mid}); !strings.Contains(string(raw), `"transfer_correct":0`) {
		t.Fatalf("flagged source still counted: %s", raw)
	}
	setID, pipelineTask, pipelineProblem := uuid.NewString(), uuid.NewString(), uuid.NewString()
	if _, err := pool.Exec(ctx, `INSERT INTO practice_sets(id,user_id,source,total_count,check_request_id,check_request_payload)
		VALUES($1,$2,'MANUAL',1,$3,'{}'::jsonb)`, setID, uid, pendingID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO generation_tasks(id,user_id,mistake_id,gen_type,practice_set_id)
		VALUES($1,$2,$3,'VARIANT',$4)`, pipelineTask, uid, mid, setID); err != nil {
		t.Fatal(err)
	}
	attached := call("evidence.check.create", map[string]any{"id": pendingID, "mistake_id": mid, "kind": "transfer", "generation_set_id": setID})
	if !strings.Contains(string(attached), `"status":"generating"`) {
		t.Fatalf("pending pipeline resolved prematurely: %s", attached)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO generated_problems(id,task_id,user_id,mistake_id,content,status,verify_method)
		VALUES($1,$2,$3,$4,'{"stem_text":"Pipeline fresh question","options":[{"key":"A","text":"First"},{"key":"B","text":"Second"}],"answer":"B"}','ACTIVE','CROSS_MODEL')`,
		pipelineProblem, pipelineTask, uid, mid); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO practice_items(id,set_id,problem_id,mistake_id,seq) VALUES($1,$2,$3,$4,1)`,
		uuid.New(), setID, pipelineProblem, mid); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, "UPDATE generation_tasks SET status='DONE' WHERE id=$1", pipelineTask); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, "UPDATE practice_sets SET status='READY' WHERE id=$1", setID); err != nil {
		t.Fatal(err)
	}
	ready := call("evidence.check.get", map[string]any{"id": pendingID})
	if !strings.Contains(string(ready), `"status":"ready"`) || strings.Contains(string(ready), `"answer":"B"`) {
		t.Fatalf("fresh unexposed requested practice item not resolved safely: %s", ready)
	}
	if _, err := pool.Exec(ctx, "UPDATE practice_sets SET status='IN_PROGRESS',first_opened_at=now()-interval '2 seconds' WHERE id=$1", setID); err != nil {
		t.Fatal(err)
	}
	exposed := call("evidence.check.submit", map[string]any{"id": pendingID, "submission_id": uuid.NewString(), "answer": "B", "independent": true})
	if !strings.Contains(string(exposed), `"eligible":false`) || !strings.Contains(string(exposed), "source_invalid_or_question_exposed") {
		t.Fatalf("previous practice exposure counted as new independent evidence: %s", exposed)
	}
	var kp, prerequisite, unreviewed int64
	for i, target := range []*int64{&kp, &prerequisite, &unreviewed} {
		if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points(subject_id,name,level,summary)
			VALUES($1,$2,3,'A sourced concept explanation.') RETURNING id`, sid, []string{"Target", "Prerequisite", "Unreviewed"}[i]).Scan(target); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := pool.Exec(ctx, "INSERT INTO mistake_kps(mistake_id,kp_id,confirmed) VALUES($1,$2,true)", mid, kp); err != nil {
		t.Fatal(err)
	}
	for _, edge := range []struct {
		from     int64
		reviewed bool
	}{{prerequisite, true}, {unreviewed, false}} {
		if _, err := pool.Exec(ctx, `INSERT INTO knowledge_edges(from_kp,to_kp,type,reviewed)
			VALUES($1,$2,'PREREQUISITE',$3)`, edge.from, kp, edge.reviewed); err != nil {
			t.Fatal(err)
		}
	}
	materialID := uuid.NewString()
	material := map[string]any{"id": materialID, "kp_id": kp, "title": "Personal lesson", "explanation": "Review the definition.",
		"worked_example": "A worked example.", "practice_prompt": "Try this.", "practice_answer": "Reference answer.", "source_title": "My class notes"}
	created := call("evidence.material.create", material)
	if retry := call("evidence.material.create", material); string(retry) != string(created) {
		t.Fatal("material retry not stable")
	}
	if _, err := callErr(foreign, "evidence.material.get", map[string]any{"id": materialID}); status.Code(err) != codes.NotFound {
		t.Fatalf("foreign material visible: %v", err)
	}
	remediation := call("evidence.remediation", map[string]any{"id": mid})
	if !strings.Contains(string(remediation), "Personal lesson") || !strings.Contains(string(remediation), "Prerequisite") ||
		strings.Contains(string(remediation), `"name":"Unreviewed"`) {
		t.Fatalf("remediation missing owned lesson or exposing unreviewed edge: %s", remediation)
	}
	var saved evidenceMaterial
	if err := json.Unmarshal(created, &saved); err != nil {
		t.Fatal(err)
	}
	material["explanation"], material["base_updated_at"] = "Updated explanation.", saved.UpdatedAt
	call("evidence.material.update", material)
	material["explanation"] = "Stale edit."
	if _, err := callErr(uid, "evidence.material.update", material); status.Code(err) != codes.Aborted {
		t.Fatalf("stale material edit accepted: %v", err)
	}
	completed := call("evidence.material.complete", map[string]any{"id": materialID})
	if !strings.Contains(string(completed), `"completed":true`) {
		t.Fatalf("completion not persisted: %s", completed)
	}
	var mastery string
	if err := pool.QueryRow(ctx, "SELECT mastery::text FROM mistakes WHERE id=$1", mid).Scan(&mastery); err != nil || mastery != "UNMASTERED" {
		t.Fatalf("self completion changed mastery: %q %v", mastery, err)
	}
}
