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
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestStudyWorkflowSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	uid, foreign := uuid.New(), uuid.New()
	var sid int16
	if err := pool.QueryRow(ctx, `INSERT INTO subjects(id,name)
		SELECT n::smallint,$1 FROM generate_series(31000,31999) n
		WHERE NOT EXISTS(SELECT 1 FROM subjects WHERE id=n) ORDER BY n LIMIT 1 RETURNING id`, "study-"+uid.String()[:8]).Scan(&sid); err != nil {
		t.Fatal(err)
	}
	defer func() {
		for _, query := range []string{
			"DELETE FROM notebook_study_plans WHERE user_id=$1",
			"DELETE FROM mistake_attempts WHERE user_id=$1",
			"DELETE FROM mistake_learning_records WHERE user_id=$1",
			"DELETE FROM mistakes WHERE user_id=$1",
			"DELETE FROM users WHERE id=$1",
		} {
			if _, err := pool.Exec(ctx, query, uid); err != nil {
				t.Error(err)
			}
		}
		if _, err := pool.Exec(ctx, "DELETE FROM subjects WHERE id=$1", sid); err != nil {
			t.Error(err)
		}
	}()
	if _, err := pool.Exec(ctx, "INSERT INTO users(id,grade) VALUES($1,3)", uid); err != nil {
		t.Fatal(err)
	}
	first, second := uuid.New(), uuid.New()
	for _, id := range []uuid.UUID{first, second} {
		if _, err := pool.Exec(ctx, `INSERT INTO mistakes(id,user_id,subject_id,content)
			VALUES($1,$2,$3,'{"stem_text":"Test","answer":"SECRET_ANSWER","analysis":"SECRET_ANALYSIS"}')`, id, uid, sid); err != nil {
			t.Fatal(err)
		}
	}
	for i, kind := range []string{"redo", "correction", "redo"} {
		if _, err := pool.Exec(ctx, `INSERT INTO mistake_attempts(id,user_id,mistake_id,kind,answer,note,is_correct,independent,hints_used,duration_seconds,created_at)
			VALUES($1,$2,$3,$4,'attempt','',false,true,false,30,now()-($5::int*interval '1 minute'))`,
			uuid.New(), uid, first, kind, 60-i*15); err != nil {
			t.Fatal(err)
		}
	}
	srv := NewMistakeServer(pool)
	req := studyRequest{
		ID: uuid.NewString(), Name: "Exam preparation", ExamDate: time.Now().UTC().Format("2006-01-02"),
		MinutesPerDay: 5, MinutesPerQuestion: 5, TimeZone: "UTC",
	}
	plan, err := srv.studyPlanCreate(ctx, uid, req)
	if err != nil || len(plan.Tasks) != 1 || plan.Tasks[0].MistakeID != first.String() || len(plan.Unscheduled) != 1 {
		t.Fatalf("plan: %+v %v", plan, err)
	}
	retry, err := srv.studyPlanCreate(ctx, uid, req)
	if err != nil || !retry.CreatedAt.Equal(plan.CreatedAt) {
		t.Fatalf("idempotent plan creation: %+v %v", retry, err)
	}
	yes := true
	if _, err := srv.studyPlanAction(ctx, uid, "study.plan.complete", studyRequest{ID: plan.ID, TaskID: plan.Tasks[0].ID, Completed: &yes}); err != nil {
		t.Fatal(err)
	}
	if _, err := srv.studyPlanAction(ctx, foreign, "study.plan.get", studyRequest{ID: plan.ID}); status.Code(err) != codes.NotFound {
		t.Fatalf("foreign plan access: %v", err)
	}
	report, err := srv.studyReport(ctx, uid, studyRequest{Days: 30})
	if err != nil {
		t.Fatal(err)
	}
	result := report.(map[string]any)
	if result["repeat_wrong_mistakes"] != 1 || result["correction_recurrence"] != 1 || result["independent_correct"] != 0 || result["mastery_evidence"] != "self_reported" {
		t.Fatalf("report: %+v", report)
	}
	for _, level := range []studyInt{1, 2, 3} {
		hints, err := srv.studyHints(ctx, uid, studyRequest{ID: first.String(), Level: level})
		if err != nil {
			t.Fatal(err)
		}
		raw, _ := json.Marshal(hints)
		if strings.Contains(string(raw), "SECRET_ANSWER") != (level == 3) {
			t.Fatalf("answer reveal at level %d: %s", level, raw)
		}
	}
	if _, err := srv.studyHints(ctx, foreign, studyRequest{ID: first.String(), Level: 3}); status.Code(err) != codes.NotFound {
		t.Fatalf("foreign hint access: %v", err)
	}
	var mastery string
	if err := pool.QueryRow(ctx, "SELECT mastery FROM mistakes WHERE id=$1", first).Scan(&mastery); err != nil || mastery != "UNMASTERED" {
		t.Fatalf("manual task completion must not certify mastery: %s %v", mastery, err)
	}
	if _, err := pool.Exec(ctx, "INSERT INTO notebook_merges(source_id,target_id,user_id) VALUES($1,$2,$3)", first, second, uid); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, "UPDATE mistakes SET archived_at=now() WHERE id=$1", first); err != nil {
		t.Fatal(err)
	}
	report, err = srv.studyReport(ctx, uid, studyRequest{Days: 30})
	if err != nil || report.(map[string]any)["attempts"] != 3 || report.(map[string]any)["correction_recurrence"] != 1 {
		t.Fatalf("merged history lost from report: %+v %v", report, err)
	}
}
