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

func notebookSmokeCall(t *testing.T, s *server.MistakeServer, uid uuid.UUID, op string, body any) json.RawMessage {
	t.Helper()
	raw, _ := json.Marshal(body)
	resp, err := s.Notebook(smokeCtx(uid), &mistakev1.NotebookRequest{Operation: op, Payload: raw})
	if err != nil {
		t.Fatalf("%s: %v", op, err)
	}
	return resp.Payload
}

func notebookSmokeMistake(t *testing.T, pool *pgxpool.Pool, uid uuid.UUID, stem string) string {
	t.Helper()
	id := uuid.NewString()
	content, _ := json.Marshal(map[string]any{"stem_text": stem, "my_answer": "original wrong answer", "images": []string{"owned/image/" + id}})
	if _, err := pool.Exec(context.Background(), `INSERT INTO mistakes(id,user_id,subject_id,content) VALUES($1,$2,1,$3)`,
		id, uid, content); err != nil {
		t.Fatal(err)
	}
	return id
}

func TestNotebookOriginalAttemptsAndTenantSmoke(t *testing.T) {
	pool := smokePool(t)
	uid, foreign := smokeUser(t, pool), smokeUser(t, pool)
	s := server.NewMistakeServer(pool)
	id := notebookSmokeMistake(t, pool, uid, "original question")
	ctx := context.Background()
	if _, err := pool.Exec(ctx, `UPDATE mistakes SET content='{"stem_text":"edited","my_answer":"corrected"}' WHERE id=$1`, id); err != nil {
		t.Fatal(err)
	}
	raw := notebookSmokeCall(t, s, uid, "learning.get", map[string]any{"id": id})
	var record struct {
		OriginalContent map[string]any `json:"original_content"`
		Dossier         map[string]any `json:"dossier"`
		UpdatedAt       string         `json:"updated_at"`
	}
	if err := json.Unmarshal(raw, &record); err != nil {
		t.Fatal(err)
	}
	if record.OriginalContent["stem_text"] != "original question" || record.Dossier["original_answer"] != "original wrong answer" {
		t.Fatalf("original clobbered: %s", raw)
	}
	updated := notebookSmokeCall(t, s, uid, "learning.put", map[string]any{"id": id, "base_updated_at": record.UpdatedAt,
		"dossier": map[string]any{"personal_note": "remember this", "causes": []any{map[string]any{"code": "reading", "step": "1", "note": "check units", "confirmed": true}}}})
	var next struct {
		UpdatedAt string `json:"updated_at"`
	}
	_ = json.Unmarshal(updated, &next)
	if next.UpdatedAt == record.UpdatedAt {
		t.Fatal("learning update did not advance timestamp")
	}
	for _, body := range []map[string]any{
		{"id": id, "dossier": map[string]any{"original_answer": "replacement"}},
		{"id": id, "base_updated_at": record.UpdatedAt, "dossier": map[string]any{"personal_note": "stale"}},
	} {
		raw, _ := json.Marshal(body)
		if _, err := s.Notebook(smokeCtx(uid), &mistakev1.NotebookRequest{Operation: "learning.put", Payload: raw}); err == nil {
			t.Fatal("immutable or stale write accepted")
		}
	}
	if _, err := pool.Exec(ctx, `UPDATE mistake_learning_records SET original_content='{}' WHERE mistake_id=$1`, id); err == nil {
		t.Fatal("DB accepted original overwrite")
	}
	attempt := map[string]any{"id": id, "attempt_id": uuid.NewString(), "kind": "redo", "answer": "new answer", "note": "self report", "is_correct": true, "independent": true, "hints_used": false, "duration_seconds": 25}
	first := notebookSmokeCall(t, s, uid, "attempt.create", attempt)
	second := notebookSmokeCall(t, s, uid, "attempt.create", attempt)
	if string(first) != string(second) {
		t.Fatal("retry changed append-only attempt")
	}
	attempt["answer"] = "different"
	changed, _ := json.Marshal(attempt)
	if _, err := s.Notebook(smokeCtx(uid), &mistakev1.NotebookRequest{Operation: "attempt.create", Payload: changed}); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("changed retry: %v", err)
	}
	var mastery, answer string
	if err := pool.QueryRow(ctx, `SELECT mastery::text,content->>'my_answer' FROM mistakes WHERE id=$1`, id).Scan(&mastery, &answer); err != nil {
		t.Fatal(err)
	}
	if mastery != "UNMASTERED" || answer != "corrected" {
		t.Fatalf("self-report changed learning state: %s %s", mastery, answer)
	}
	for _, op := range []string{"learning.get", "attempt.list", "recycle.restore"} {
		body, _ := json.Marshal(map[string]any{"id": id})
		if _, err := s.Notebook(smokeCtx(foreign), &mistakev1.NotebookRequest{Operation: op, Payload: body}); status.Code(err) != codes.NotFound {
			t.Fatalf("foreign %s: %v", op, err)
		}
	}
	if _, err := pool.Exec(ctx, `UPDATE users SET deleted_at=now() WHERE id=$1`, foreign); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Notebook(smokeCtx(foreign), &mistakev1.NotebookRequest{Operation: "notebook.list", Payload: []byte(`{}`)}); status.Code(err) != codes.Unauthenticated {
		t.Fatalf("deleted account: %v", err)
	}
}

func TestNotebookSmartMergeRecycleSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	s := server.NewMistakeServer(pool)
	ctx := context.Background()
	source := notebookSmokeMistake(t, pool, uid, "X + 1 = 2")
	target := notebookSmokeMistake(t, pool, uid, "x+1=2")
	unrelated := notebookSmokeMistake(t, pool, uid, "x-1=2")
	variant := notebookSmokeMistake(t, pool, uid, "x+1=2")
	if _, err := pool.Exec(ctx, `UPDATE mistakes SET source='PRACTICE_VARIANT' WHERE id=$1`, variant); err != nil {
		t.Fatal(err)
	}
	manual, smart := uuid.NewString(), uuid.NewString()
	notebookSmokeCall(t, s, uid, "notebook.create", map[string]any{"id": manual, "name": "manual", "kind": "manual"})
	notebookSmokeCall(t, s, uid, "notebook.add", map[string]any{"id": manual, "mistake_id": source})
	notebookSmokeCall(t, s, uid, "learning.put", map[string]any{"id": source, "dossier": map[string]any{"causes": []any{map[string]any{"code": "calculation", "confirmed": true}}}})
	notebookSmokeCall(t, s, uid, "notebook.create", map[string]any{"id": smart, "name": "calculation", "kind": "smart",
		"filters": map[string]any{"subject_id": 1, "mastery": "UNMASTERED", "causes": []string{"calculation"}}})
	var items struct {
		Items []struct {
			ID string `json:"id"`
		} `json:"items"`
	}
	_ = json.Unmarshal(notebookSmokeCall(t, s, uid, "notebook.items", map[string]any{"id": smart}), &items)
	if len(items.Items) != 1 || items.Items[0].ID != source {
		t.Fatalf("smart scope: %+v", items)
	}
	_ = json.Unmarshal(notebookSmokeCall(t, s, uid, "duplicates.find", map[string]any{"id": source}), &items)
	if len(items.Items) != 1 || items.Items[0].ID != target {
		t.Fatalf("duplicate scope: %+v", items)
	}
	attemptID := uuid.NewString()
	notebookSmokeCall(t, s, uid, "attempt.create", map[string]any{"id": source, "attempt_id": attemptID, "kind": "correction", "answer": "2"})
	tagID := uuid.NewString()
	if _, err := pool.Exec(ctx, `INSERT INTO tags(id,user_id,name,type) VALUES($1,$2,'merge tag','CUSTOM')`, tagID, uid); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO mistake_tags(mistake_id,tag_id) VALUES($1,$2)`, source, tagID); err != nil {
		t.Fatal(err)
	}
	var kpID int64
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points(subject_id,name,level,code) VALUES(1,'merge knowledge',3,$1) RETURNING id`,
		"nb-"+uuid.NewString()).Scan(&kpID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO mistake_kps(mistake_id,kp_id,confirmed) VALUES($1,$2,true)`, source, kpID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO mistake_kps(mistake_id,kp_id,confirmed) VALUES($1,$2,false)`, target, kpID); err != nil {
		t.Fatal(err)
	}
	knowledgeBook := uuid.NewString()
	notebookSmokeCall(t, s, uid, "notebook.create", map[string]any{"id": knowledgeBook, "name": "confirmed knowledge", "kind": "smart",
		"filters": map[string]any{"kp_id": kpID}})
	_ = json.Unmarshal(notebookSmokeCall(t, s, uid, "notebook.items", map[string]any{"id": knowledgeBook}), &items)
	if len(items.Items) != 1 || items.Items[0].ID != source {
		t.Fatalf("unconfirmed knowledge matched smart filter: %+v", items)
	}
	planID, logID := uuid.NewString(), uuid.NewString()
	if _, err := pool.Exec(ctx, `INSERT INTO review_plans(id,user_id,mistake_id,next_review_at) VALUES($1,$2,$3,now())`, planID, uid, source); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO review_logs(id,plan_id,user_id,mistake_id,grade) VALUES($1,$2,$3,$4,'FORGOT')`, logID, planID, uid, source); err != nil {
		t.Fatal(err)
	}
	notebookSmokeCall(t, s, uid, "duplicates.merge", map[string]any{"id": source, "target_id": target})
	notebookSmokeCall(t, s, uid, "duplicates.merge", map[string]any{"id": source, "target_id": target})
	var preserved bool
	if err := pool.QueryRow(ctx, `SELECT
		EXISTS(SELECT 1 FROM mistakes WHERE id=$1 AND archived_at IS NOT NULL AND deleted_at IS NULL)
		AND EXISTS(SELECT 1 FROM mistake_attempts WHERE id=$2 AND mistake_id=$1)
		AND EXISTS(SELECT 1 FROM review_logs WHERE id=$3 AND mistake_id=$1 AND plan_id=$4)
		AND EXISTS(SELECT 1 FROM notebook_mistakes WHERE notebook_id=$5 AND mistake_id=$6)
		AND EXISTS(SELECT 1 FROM mistake_learning_records WHERE mistake_id=$1)
		AND EXISTS(SELECT 1 FROM mistake_tags WHERE mistake_id=$6 AND tag_id=$7 AND deleted_at IS NULL)
		AND EXISTS(SELECT 1 FROM mistake_kps WHERE mistake_id=$6 AND kp_id=$8 AND confirmed AND deleted_at IS NULL)
		AND EXISTS(SELECT 1 FROM mistakes WHERE id=$6 AND jsonb_array_length(content->'images')=2)`,
		source, attemptID, logID, planID, manual, target, tagID, kpID).Scan(&preserved); err != nil {
		t.Fatal(err)
	}
	if !preserved {
		t.Fatal("merge lost source histories, images, or notebook membership")
	}
	var attempts struct {
		Items []json.RawMessage `json:"items"`
	}
	_ = json.Unmarshal(notebookSmokeCall(t, s, uid, "attempt.list", map[string]any{"id": target}), &attempts)
	if len(attempts.Items) != 1 {
		t.Fatalf("merged history not visible: %+v", attempts)
	}
	var before int64
	if err := pool.QueryRow(ctx, `UPDATE mistakes SET deleted_at=now() WHERE id=$1 RETURNING sync_seq`, unrelated).Scan(&before); err != nil {
		t.Fatal(err)
	}
	restored := notebookSmokeCall(t, s, uid, "recycle.restore", map[string]any{"id": unrelated})
	var entity struct {
		SyncSeq   int64      `json:"sync_seq"`
		DeletedAt *time.Time `json:"deleted_at"`
	}
	_ = json.Unmarshal(restored, &entity)
	if entity.DeletedAt != nil || entity.SyncSeq <= before {
		t.Fatalf("restore did not emit newer state: %s", restored)
	}
}

func TestNotebookBackupRelatedHistorySmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	s := server.NewMistakeServer(pool)
	ctx := context.Background()
	id := notebookSmokeMistake(t, pool, uid, "full history backup")
	book, review, log, study := uuid.NewString(), uuid.NewString(), uuid.NewString(), uuid.NewString()
	notebookSmokeCall(t, s, uid, "notebook.create", map[string]any{"id": book, "name": "backup book", "kind": "manual"})
	notebookSmokeCall(t, s, uid, "notebook.add", map[string]any{"id": book, "mistake_id": id})
	if _, err := pool.Exec(ctx, `INSERT INTO review_plans(id,user_id,mistake_id,next_review_at,review_count,lapse_count) VALUES($1,$2,$3,now(),2,1)`, review, uid, id); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO review_logs(id,plan_id,user_id,mistake_id,grade) VALUES($1,$2,$3,$4,'FUZZY')`, log, review, uid, id); err != nil {
		t.Fatal(err)
	}
	studyPayload, _ := json.Marshal(map[string]any{"id": study, "request": map[string]any{"id": study, "notebook_id": book, "subject_id": 1},
		"tasks": []any{map[string]any{"id": id, "mistake_id": id, "status": "pending"}}, "unscheduled": []string{}})
	if _, err := pool.Exec(ctx, `INSERT INTO notebook_study_plans(id,user_id,payload) VALUES($1,$2,$3)`, study, uid, studyPayload); err != nil {
		t.Fatal(err)
	}
	archive := notebookSmokeCall(t, s, uid, "backup.export", map[string]any{})
	tx, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	for _, stmt := range []string{
		`DELETE FROM notebook_study_plans WHERE user_id=$1`,
		`DELETE FROM review_logs WHERE user_id=$1`,
		`DELETE FROM review_plans WHERE user_id=$1`,
		`DELETE FROM notebooks WHERE user_id=$1`,
		`DELETE FROM mistakes WHERE user_id=$1`,
	} {
		if _, err := tx.Exec(ctx, stmt, uid); err != nil {
			t.Fatal(err)
		}
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	notebookSmokeCall(t, s, uid, "backup.restore", json.RawMessage(archive))
	notebookSmokeCall(t, s, uid, "backup.restore", json.RawMessage(archive))
	var reviewPreserved, membershipPreserved, studyPreserved bool
	if err := pool.QueryRow(ctx, `SELECT
		EXISTS(SELECT 1 FROM review_logs l JOIN review_plans p ON p.id=l.plan_id
		 WHERE l.id=$1 AND l.plan_id=$2 AND l.mistake_id=$3 AND l.user_id=$4
		 AND p.user_id=$4 AND p.mistake_id=$3 AND p.review_count=2 AND p.lapse_count=1),
		EXISTS(SELECT 1 FROM notebook_mistakes WHERE notebook_id=$5 AND mistake_id=$3),
		EXISTS(SELECT 1 FROM notebook_study_plans WHERE id=$6 AND user_id=$4 AND payload=$7::jsonb)`,
		log, review, id, uid, book, study, studyPayload).Scan(&reviewPreserved, &membershipPreserved, &studyPreserved); err != nil {
		t.Fatal(err)
	}
	if !reviewPreserved {
		t.Error("portable backup lost review log, owning plan, or plan counters")
	}
	if !membershipPreserved {
		t.Error("portable backup lost notebook membership")
	}
	if !studyPreserved {
		var actual []byte
		err := pool.QueryRow(ctx, `SELECT payload FROM notebook_study_plans WHERE id=$1 AND user_id=$2`, study, uid).Scan(&actual)
		t.Errorf("portable backup lost or changed study payload: lookup=%v got=%s want=%s", err, actual, studyPayload)
	}
}

func TestNotebookBackupStudyCatalogMappingOnceSmoke(t *testing.T) {
	pool := smokePool(t)
	ctx := context.Background()
	uid := smokeUser(t, pool)
	s := server.NewMistakeServer(pool)
	var subject int16
	subjectName := "backup-" + uid.String()[:8]
	kpName := "Backup catalog knowledge"
	kpCode := "backup-" + uid.String()
	if err := pool.QueryRow(ctx, `INSERT INTO subjects(id,name)
		SELECT n::smallint,$1 FROM generate_series(32001,32767) n
		WHERE NOT EXISTS(SELECT 1 FROM subjects WHERE id=n) ORDER BY n LIMIT 1 RETURNING id`, subjectName).Scan(&subject); err != nil {
		t.Fatal(err)
	}
	var kp int64
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points(subject_id,name,level,code)
		VALUES($1,$2,3,$3) RETURNING id`, subject, kpName, kpCode).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	const oldSubject = 32000
	const oldKP = 90000001
	for _, version := range []string{"missing", "null", "current"} {
		t.Run(version, func(t *testing.T) {
			id := uuid.NewString()
			request := map[string]any{"id": id, "subject_id": oldSubject, "kp_ids": []int64{oldKP}, "name": "Current plan"}
			plan := map[string]any{
				"id": id, "user_id": uid.String(), "created_at": time.Now().UTC().Format(time.RFC3339Nano),
				"payload": map[string]any{"id": id, "request": request, "tasks": []any{}, "unscheduled": []any{}},
			}
			switch version {
			case "null":
				plan["create_request"] = nil
			case "current":
				plan["create_request"] = map[string]any{"id": id, "subject_id": oldSubject, "kp_ids": []int64{oldKP}, "name": "Original plan"}
			}
			manifest := map[string]any{
				"format_version": 1, "owner_id": uid.String(),
				"subjects":         []any{map[string]any{"id": oldSubject, "name": subjectName}},
				"knowledge_points": []any{map[string]any{"id": oldKP, "subject_id": oldSubject, "name": kpName, "code": kpCode}},
				"study_plans":      []any{plan},
			}
			notebookSmokeCall(t, s, uid, "backup.restore", manifest)
			notebookSmokeCall(t, s, uid, "backup.restore", manifest)
			var actualSubject, creationSubject int16
			var actualKP, creationKP int64
			var creationName string
			if err := pool.QueryRow(ctx, `SELECT (payload->'request'->>'subject_id')::smallint,
					(payload->'request'->'kp_ids'->>0)::bigint,(create_request->>'subject_id')::smallint,
					(create_request->'kp_ids'->>0)::bigint,create_request->>'name'
					FROM notebook_study_plans WHERE id=$1 AND user_id=$2`, id, uid).
				Scan(&actualSubject, &actualKP, &creationSubject, &creationKP, &creationName); err != nil {
				t.Fatal(err)
			}
			wantName := "Current plan"
			if version == "current" {
				wantName = "Original plan"
			}
			if actualSubject != subject || creationSubject != subject || actualKP != kp || creationKP != kp || creationName != wantName {
				t.Fatalf("catalog mapping or immutable request changed: %d/%d %d/%d %s",
					actualSubject, creationSubject, actualKP, creationKP, creationName)
			}
		})
	}
}
func TestNotebookBackupRoundtripRollbackSmoke(t *testing.T) {
	pool := smokePool(t)
	uid, foreign := smokeUser(t, pool), smokeUser(t, pool)
	s := server.NewMistakeServer(pool)
	id := notebookSmokeMistake(t, pool, uid, "backup source")
	notebookSmokeCall(t, s, uid, "attempt.create", map[string]any{"id": id, "attempt_id": uuid.NewString(), "kind": "redo", "answer": "retry"})
	archive := notebookSmokeCall(t, s, uid, "backup.export", map[string]any{})
	var manifest map[string]json.RawMessage
	if err := json.Unmarshal(archive, &manifest); err != nil {
		t.Fatal(err)
	}
	notebookSmokeCall(t, s, uid, "backup.restore", manifest)
	notebookSmokeCall(t, s, uid, "backup.restore", manifest)
	if _, err := s.Notebook(smokeCtx(foreign), &mistakev1.NotebookRequest{Operation: "backup.restore", Payload: archive}); status.Code(err) != codes.PermissionDenied {
		t.Fatalf("foreign restore: %v", err)
	}
	// Re-key one mistake/record and add a deliberate late attempt collision.
	var mistakes []map[string]any
	var records []map[string]any
	var attempts []map[string]any
	_ = json.Unmarshal(manifest["mistakes"], &mistakes)
	_ = json.Unmarshal(manifest["records"], &records)
	_ = json.Unmarshal(manifest["attempts"], &attempts)
	newID := uuid.NewString()
	mistakes[0]["id"] = newID
	records[0]["mistake_id"] = newID
	attempts[0]["mistake_id"] = newID // Reuses a committed attempt UUID from the old mistake.
	manifest["mistakes"], _ = json.Marshal(mistakes)
	manifest["records"], _ = json.Marshal(records)
	manifest["attempts"], _ = json.Marshal(attempts)
	bad, _ := json.Marshal(manifest)
	if _, err := s.Notebook(smokeCtx(uid), &mistakev1.NotebookRequest{Operation: "backup.restore", Payload: bad}); status.Code(err) != codes.AlreadyExists {
		t.Fatalf("late collision: %v", err)
	}
	var exists bool
	if err := pool.QueryRow(context.Background(), `SELECT EXISTS(SELECT 1 FROM mistakes WHERE id=$1)`, newID).Scan(&exists); err != nil {
		t.Fatal(err)
	}
	if exists {
		t.Fatal("failed restore did not roll back preceding inserts")
	}
	// Restore the source into the same owner's empty account state.
	if _, err := pool.Exec(context.Background(), `DELETE FROM mistakes WHERE id=$1 AND user_id=$2`, id, uid); err != nil {
		t.Fatal(err)
	}
	notebookSmokeCall(t, s, uid, "backup.restore", json.RawMessage(archive))
	var count int
	if err := pool.QueryRow(context.Background(), `SELECT count(*) FROM mistake_attempts WHERE mistake_id=$1 AND user_id=$2`, id, uid).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 1 {
		t.Fatalf("backup lost attempts: %d", count)
	}
}
