package server_test

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func prioritySmokeCleanup(t *testing.T, pool *pgxpool.Pool, users ...uuid.UUID) {
	t.Helper()
	t.Cleanup(func() {
		for _, uid := range users {
			if _, err := pool.Exec(context.Background(), `DELETE FROM notebooks WHERE user_id=$1`, uid); err != nil {
				t.Error(err)
			}
			if _, err := pool.Exec(context.Background(), `DELETE FROM priority_learning_documents WHERE user_id=$1`, uid); err != nil {
				t.Error(err)
			}
			if _, err := pool.Exec(context.Background(), `DELETE FROM mistakes WHERE user_id=$1`, uid); err != nil {
				t.Error(err)
			}
			if _, err := pool.Exec(context.Background(), `DELETE FROM users WHERE id=$1`, uid); err != nil {
				t.Error(err)
			}
		}
	})
}

func prioritySmokeError(t *testing.T, s *server.MistakeServer, uid uuid.UUID, op string, body any, code codes.Code) {
	t.Helper()
	raw, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Notebook(smokeCtx(uid), &mistakev1.NotebookRequest{Operation: op, Payload: raw}); status.Code(err) != code {
		t.Fatalf("%s expected %s, got %v", op, code, err)
	}
}

func prioritySmokeObject(t *testing.T, raw []byte) map[string]any {
	t.Helper()
	var result map[string]any
	if err := json.Unmarshal(raw, &result); err != nil {
		t.Fatal(err)
	}
	return result
}

func TestPriorityNotebookOutboxRetriesSmoke(t *testing.T) {
	pool := smokePool(t)
	uid, other := smokeUser(t, pool), smokeUser(t, pool)
	prioritySmokeCleanup(t, pool, uid, other)
	s := server.NewMistakeServer(pool)
	notebookID := uuid.NewString()
	book := map[string]any{"id": notebookID, "name": "Offline notebook", "kind": "smart", "filters": map[string]any{"subject_id": 1}}
	created := notebookSmokeCall(t, s, uid, "notebook.create", book)
	if string(created) != string(notebookSmokeCall(t, s, uid, "notebook.create", book)) {
		t.Fatal("identical notebook retry changed record or timestamp")
	}
	book["name"] = "Different payload"
	prioritySmokeError(t, s, uid, "notebook.create", book, codes.AlreadyExists)
	book["name"] = "Offline notebook"
	book["filters"] = map[string]any{}
	prioritySmokeError(t, s, uid, "notebook.create", book, codes.AlreadyExists)
	book["filters"] = map[string]any{"subject_id": 1}
	prioritySmokeError(t, s, other, "notebook.create", book, codes.AlreadyExists)
	if string(created) != string(notebookSmokeCall(t, s, uid, "notebook.get", map[string]any{"id": notebookID})) {
		t.Fatal("foreign/conflicting create modified saved notebook")
	}
	notebookSmokeCall(t, s, uid, "notebook.delete", map[string]any{"id": notebookID})
	prioritySmokeError(t, s, uid, "notebook.create", book, codes.AlreadyExists)

	mistakeID := notebookSmokeMistake(t, pool, uid, "Learning replay")
	initial := prioritySmokeObject(t, notebookSmokeCall(t, s, uid, "learning.get", map[string]any{"id": mistakeID}))
	dossier := map[string]any{"personal_note": "Offline annotation", "causes": []any{
		map[string]any{"code": "reading", "confirmed": true, "step": "1", "note": "Check the sign"},
	}}
	update := map[string]any{"id": mistakeID, "base_updated_at": initial["updated_at"], "dossier": dossier}
	saved := notebookSmokeCall(t, s, uid, "learning.put", update)
	savedObject := prioritySmokeObject(t, saved)
	if savedObject["updated_at"] == initial["updated_at"] {
		t.Fatal("annotation did not advance timestamp")
	}
	if string(saved) != string(notebookSmokeCall(t, s, uid, "learning.put", update)) {
		t.Fatal("lost-ack learning retry changed saved record or timestamp")
	}
	dossier["original_answer"] = "attempted overwrite"
	prioritySmokeError(t, s, uid, "learning.put", update, codes.InvalidArgument)
	delete(dossier, "original_answer")
	dossier["personal_note"] = "Changed stale annotation"
	prioritySmokeError(t, s, uid, "learning.put", update, codes.Aborted)
	dossier["personal_note"] = "Offline annotation"
	prioritySmokeError(t, s, other, "learning.put", update, codes.NotFound)
	update["base_updated_at"] = savedObject["updated_at"]
	if string(saved) != string(notebookSmokeCall(t, s, uid, "learning.put", update)) {
		t.Fatal("same-content current-version learning PUT advanced timestamp")
	}
	dossier["personal_note"] = "Later annotation"
	later := notebookSmokeCall(t, s, uid, "learning.put", update)
	if prioritySmokeObject(t, later)["updated_at"] == savedObject["updated_at"] {
		t.Fatal("changed annotation did not advance timestamp")
	}
	dossier["personal_note"] = "Offline annotation"
	prioritySmokeError(t, s, uid, "learning.put", update, codes.Aborted)
	if string(later) != string(notebookSmokeCall(t, s, uid, "learning.get", map[string]any{"id": mistakeID})) {
		t.Fatal("stale annotation replaced later edit")
	}
}

func TestPriorityPapersAndWorkSmoke(t *testing.T) {
	pool := smokePool(t)
	uid, other := smokeUser(t, pool), smokeUser(t, pool)
	prioritySmokeCleanup(t, pool, uid, other)
	s := server.NewMistakeServer(pool)
	mistake := notebookSmokeMistake(t, pool, uid, "wrong question")
	foreign := notebookSmokeMistake(t, pool, other, "foreign question")
	paperID, correctID, wrongID, omittedID := uuid.NewString(), uuid.NewString(), uuid.NewString(), uuid.NewString()
	questions := []map[string]any{
		{"id": correctID, "number": "1(a)", "stem_text": "correct", "answer": "4", "max_score": 5, "earned_score": 5, "original_location": "page 1"},
		{"id": wrongID, "number": "1(b)", "stem_text": "wrong", "answer": "3", "max_score": 5, "earned_score": 0, "mistake_id": mistake},
		{"id": omittedID, "number": "2", "stem_text": "unanswered", "omitted": true, "max_score": 10, "earned_score": nil, "original_location": "page 2"},
	}
	paper := map[string]any{"id": paperID, "name": "Full exam", "subject_id": 1, "kind": "exam", "occurred_on": "2026-10-29",
		"source_title": "Original exam", "materials": "Shared source material", "images": []string{uid.String() + "/2026-10/source.jpg"}, "questions": questions}
	created := notebookSmokeCall(t, s, uid, "paper.create", paper)
	result := prioritySmokeObject(t, created)
	if result["total_max_score"] != float64(20) || result["total_earned_score"] != nil || result["score_complete"] != false ||
		result["question_count"] != float64(3) || result["unanswered_count"] != float64(1) {
		t.Fatalf("paper summary: %s", created)
	}
	retry := notebookSmokeCall(t, s, uid, "paper.create", paper)
	if string(created) != string(retry) {
		t.Fatal("stable create changed paper")
	}
	paper["name"] = "different retry"
	prioritySmokeError(t, s, uid, "paper.create", paper, codes.AlreadyExists)
	paper["name"] = "Full exam"
	paper["base_updated_at"] = result["updated_at"]
	paper["source_title"] = "Corrected title"
	updated := prioritySmokeObject(t, notebookSmokeCall(t, s, uid, "paper.update", paper))
	if updated["updated_at"] == result["updated_at"] {
		t.Fatal("paper update timestamp unchanged")
	}
	replayed := prioritySmokeObject(t, notebookSmokeCall(t, s, uid, "paper.update", paper))
	if replayed["updated_at"] != updated["updated_at"] || replayed["source_title"] != updated["source_title"] {
		t.Fatal("acknowledged paper retry changed saved paper/version")
	}
	paper["source_title"] = "Stale replacement"
	prioritySmokeError(t, s, uid, "paper.update", paper, codes.Aborted)
	paper["source_title"] = "Corrected title"
	paper["base_updated_at"] = updated["updated_at"]
	questions[0]["earned_score"] = 6
	prioritySmokeError(t, s, uid, "paper.update", paper, codes.InvalidArgument)
	questions[0]["earned_score"] = 5
	questions[1]["mistake_id"] = foreign
	prioritySmokeError(t, s, uid, "paper.update", paper, codes.NotFound)
	questions[1]["mistake_id"] = mistake
	prioritySmokeError(t, s, other, "paper.get", map[string]any{"id": paperID}, codes.NotFound)
	prioritySmokeError(t, s, other, "paper.delete", map[string]any{"id": paperID}, codes.NotFound)
	delete(paper, "base_updated_at")
	paper["source_title"] = "Original exam"
	afterEditRetry := prioritySmokeObject(t, notebookSmokeCall(t, s, uid, "paper.create", paper))
	if afterEditRetry["source_title"] != "Corrected title" {
		t.Fatal("original retry overwrote later paper edits")
	}

	stepID, workID := uuid.NewString(), uuid.NewString()
	work := map[string]any{"id": workID, "paper_id": paperID, "question_id": correctID, "answer": "4", "status": "guessed", "confidence": 30,
		"duration_seconds": 55, "independent": false, "hints_used": true,
		"steps": []any{map[string]any{"id": stepID, "text": "I guessed this correct answer", "images": []string{uid.String() + "/2026-10/step.png"}}}}
	firstWork := notebookSmokeCall(t, s, uid, "work.create", work)
	if string(firstWork) != string(notebookSmokeCall(t, s, uid, "work.create", work)) {
		t.Fatal("work retry changed history")
	}
	work["answer"] = "modified"
	prioritySmokeError(t, s, uid, "work.create", work, codes.AlreadyExists)
	work["answer"] = "4"
	work["id"], work["mistake_id"] = uuid.NewString(), mistake
	prioritySmokeError(t, s, uid, "work.create", work, codes.InvalidArgument)
	work["mistake_id"] = foreign
	prioritySmokeError(t, s, uid, "work.create", work, codes.NotFound)
	delete(work, "mistake_id")
	work["paper_id"] = uuid.NewString()
	prioritySmokeError(t, s, uid, "work.create", work, codes.NotFound)
	prioritySmokeError(t, s, other, "work.get", map[string]any{"id": workID}, codes.NotFound)

	feedbackID := uuid.NewString()
	feedback := map[string]any{"id": workID, "feedback_id": feedbackID, "step_id": stepID, "comment": "Self-check, still guessed",
		"is_correct": true, "earned_score": 5, "max_score": 5, "source": "teacher_confirmed"}
	prioritySmokeError(t, s, uid, "work.feedback", feedback, codes.InvalidArgument)
	feedback["source"] = "self_reported"
	feedback["step_id"] = uuid.NewString()
	prioritySmokeError(t, s, uid, "work.feedback", feedback, codes.InvalidArgument)
	feedback["step_id"] = stepID
	withFeedback := notebookSmokeCall(t, s, uid, "work.feedback", feedback)
	if string(withFeedback) != string(notebookSmokeCall(t, s, uid, "work.feedback", feedback)) {
		t.Fatal("feedback retry appended twice")
	}
	view := prioritySmokeObject(t, withFeedback)
	storedFeedback := view["feedback"].([]any)[0].(map[string]any)
	if storedFeedback["source"] != "self_reported" || storedFeedback["verified"] != false || storedFeedback["actor_id"] != uid.String() ||
		view["status"] != "guessed" || view["outcome"] != "unverified" {
		t.Fatalf("feedback authority fabricated: %s", withFeedback)
	}
	requestID := uuid.NewString()
	review := map[string]any{"id": workID, "request_id": requestID, "reason": "Need review", "feedback_id": feedbackID}
	withReview := notebookSmokeCall(t, s, uid, "work.review", review)
	if string(withReview) != string(notebookSmokeCall(t, s, uid, "work.review", review)) {
		t.Fatal("review retry appended twice")
	}
	if prioritySmokeObject(t, withReview)["open_review_requests"] != float64(1) {
		t.Fatal("review not open")
	}
	feedback["feedback_id"], feedback["source"] = uuid.NewString(), "imported_feedback"
	withSecondFeedback := prioritySmokeObject(t, notebookSmokeCall(t, s, uid, "work.feedback", feedback))
	if withSecondFeedback["open_review_requests"] != float64(1) {
		t.Fatal("new feedback implicitly closed request")
	}
	review["action"], review["resolution"] = "resolve", "Corrected step and retained the history"
	resolved := notebookSmokeCall(t, s, uid, "work.review", review)
	if string(resolved) != string(notebookSmokeCall(t, s, uid, "work.review", review)) {
		t.Fatal("resolution retry appended twice")
	}
	resolvedView := prioritySmokeObject(t, resolved)
	if resolvedView["open_review_requests"] != float64(0) || len(resolvedView["review_requests"].([]any)) != 2 {
		t.Fatalf("resolution lost history: %s", resolved)
	}
	prioritySmokeError(t, s, other, "work.review", review, codes.NotFound)
	prioritySmokeError(t, s, uid, "paper.delete", map[string]any{"id": paperID}, codes.FailedPrecondition)
	paper["base_updated_at"], paper["questions"] = updated["updated_at"], questions[1:]
	prioritySmokeError(t, s, uid, "paper.update", paper, codes.FailedPrecondition)
	var attempts int
	var mastery string
	if err := pool.QueryRow(context.Background(), `SELECT (SELECT count(*) FROM mistake_attempts WHERE user_id=$1),mastery::text FROM mistakes WHERE id=$2`, uid, mistake).Scan(&attempts, &mastery); err != nil {
		t.Fatal(err)
	}
	if attempts != 0 || mastery != "UNMASTERED" {
		t.Fatalf("work changed attempts/mastery: %d %s", attempts, mastery)
	}
}

func TestPriorityBackupAllKindsRoundTripSmoke(t *testing.T) {
	pool := smokePool(t)
	uid, other := smokeUser(t, pool), smokeUser(t, pool)
	prioritySmokeCleanup(t, pool, uid, other)
	s := server.NewMistakeServer(pool)
	mistake := notebookSmokeMistake(t, pool, uid, "backup target")
	paperID, questionID, workID := uuid.NewString(), uuid.NewString(), uuid.NewString()
	notebookSmokeCall(t, s, uid, "paper.create", map[string]any{
		"id": paperID, "name": "Roundtrip", "subject_id": 1, "kind": "homework", "occurred_on": "2026-10-29",
		"questions": []any{map[string]any{"id": questionID, "number": "1", "mistake_id": mistake, "max_score": 1, "omitted": true}},
	})
	notebookSmokeCall(t, s, uid, "work.create", map[string]any{"id": workID, "paper_id": paperID, "question_id": questionID, "mistake_id": mistake, "status": "unable"})
	now := time.Now().UTC()
	checkID, materialID, pendingID := uuid.NewString(), uuid.NewString(), uuid.NewString()
	var kp int64
	if err := pool.QueryRow(context.Background(), `INSERT INTO knowledge_points(subject_id,name,level,code) VALUES(1,'priority backup',3,$1) RETURNING id`,
		"priority-"+uuid.NewString()).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := pool.Exec(context.Background(), `DELETE FROM knowledge_points WHERE id=$1`, kp); err != nil {
			t.Error(err)
		}
	})
	check := map[string]any{"id": checkID, "mistake_id": mistake, "kind": "transfer", "delay_days": 0,
		"problem_id": uuid.NewString(), "problem": map[string]any{"stem_text": "snapshot", "images": []string{}}, "expected_answer": "private expected answer",
		"analysis": "private analysis", "created_at": now, "available_at": now, "revealed_at": nil, "submission": nil}
	material := map[string]any{"id": materialID, "kp_id": kp, "title": "Personal note", "provenance": "personal_note", "completed": true, "created_at": now, "updated_at": now,
		"explanation": "why", "worked_example": "example", "practice_prompt": "try", "practice_answer": "answer"}
	for kind, document := range map[string]map[string]any{"check": check, "material": material} {
		raw, _ := json.Marshal(document)
		if _, err := pool.Exec(context.Background(), `INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,$3,$4)`,
			document["id"], uid, kind, raw); err != nil {
			t.Fatal(err)
		}
	}
	missingSet := uuid.NewString()
	pending := map[string]any{"id": pendingID, "mistake_id": mistake, "kind": "delayed", "delay_days": 7,
		"problem_id": "", "problem": map[string]any{}, "expected_answer": "", "analysis": "",
		"created_at": now, "available_at": now.Add(7 * 24 * time.Hour), "revealed_at": nil, "submission": nil,
		"generation_set_id": missingSet, "generation_status": "pending"}
	pendingRaw, _ := json.Marshal(pending)
	if _, err := pool.Exec(context.Background(), `INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'check',$3)`,
		pendingID, uid, pendingRaw); err != nil {
		t.Fatal(err)
	}
	manifest := notebookSmokeCall(t, s, uid, "backup.export", map[string]any{})
	var backup map[string]any
	_ = json.Unmarshal(manifest, &backup)
	if len(backup["priority_documents"].([]any)) != 5 {
		t.Fatalf("new documents omitted: %s", manifest)
	}
	if _, err := pool.Exec(context.Background(), `DELETE FROM priority_learning_documents WHERE user_id=$1`, uid); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 2; i++ {
		restored := prioritySmokeObject(t, notebookSmokeCall(t, s, uid, "backup.restore", backup))
		if restored["priority_documents"] != float64(5) {
			t.Fatal(restored)
		}
	}
	var count int
	var expected string
	if err := pool.QueryRow(context.Background(), `SELECT (SELECT count(*) FROM priority_learning_documents WHERE user_id=$1),payload->>'expected_answer'
		FROM priority_learning_documents WHERE id=$2 AND user_id=$1`, uid, checkID).Scan(&count, &expected); err != nil {
		t.Fatal(err)
	}
	if count != 5 || expected != "private expected answer" {
		t.Fatalf("roundtrip lost data: %d %s", count, expected)
	}
	var generationStatus, generationSet string
	if err := pool.QueryRow(context.Background(), `SELECT payload->>'generation_status',payload->>'generation_set_id'
		FROM priority_learning_documents WHERE id=$1 AND user_id=$2`, pendingID, uid).Scan(&generationStatus, &generationSet); err != nil {
		t.Fatal(err)
	}
	if generationStatus != "pending" || generationSet != missingSet {
		t.Fatalf("pending check snapshot changed: %s %s", generationStatus, generationSet)
	}
	if _, err := pool.Exec(context.Background(), `DELETE FROM priority_learning_documents WHERE user_id=$1`, uid); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(context.Background(), `INSERT INTO priority_learning_documents(id,user_id,kind,payload) VALUES($1,$2,'paper',$3)`,
		paperID, other, []byte(`{"id":"`+paperID+`"}`)); err != nil {
		t.Fatal(err)
	}
	prioritySmokeError(t, s, uid, "backup.restore", backup, codes.AlreadyExists)
	if err := pool.QueryRow(context.Background(), `SELECT count(*) FROM priority_learning_documents WHERE user_id=$1`, uid).Scan(&count); err != nil || count != 0 {
		t.Fatalf("collision was not atomic: count=%d err=%v", count, err)
	}
}
