package worker

import (
	"context"
	"encoding/json"
	"errors"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

func TestSyncedObjectiveAnswersDoNotCallLLM(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	for _, tc := range []struct {
		name, kind, standard, answer string
		correct                      bool
	}{
		{"numeric", "numeric", "42", "42", true},
		{"choice", "choice", "A", "a", true},
		{"output trailing spaces", "program_output", "1\n2", "1  \r\n2\n\n", true},
		{"output significant spaces", "program_output", "1 2", "12", false},
		{"blank subjective", "short_text", "A long explanation that normally needs a model to grade", "  ", false},
		{"blank proof", "proof", "", "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			attemptID, setID, _, uid := insertPendingAttempt(t, ctx, pool)
			var itemID, problemID uuid.UUID
			if err := pool.QueryRow(ctx, `DELETE FROM practice_attempts WHERE id=$1 RETURNING item_id,problem_id`, attemptID).Scan(&itemID, &problemID); err != nil {
				t.Fatal(err)
			}
			body, _ := json.Marshal(map[string]any{"stem_text": "Question", "answer_type": tc.kind, "answer": tc.standard})
			if _, err := pool.Exec(ctx, `UPDATE generated_problems SET content=$2 WHERE id=$1`, problemID, body); err != nil {
				t.Fatal(err)
			}
			srv := server.NewPracticeServer(pool, nil)
			resp, err := srv.SyncPush(auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid}), &practicev1.SyncPushRequest{Mutations: []*practicev1.AttemptMutation{
				{MutationId: attemptID.String(), ItemId: itemID.String(), ProblemId: problemID.String(), UserAnswer: tc.answer},
			}})
			if err != nil || resp.Results[0].Status != "applied" {
				t.Fatalf("sync: %v %v", resp, err)
			}
			llm := &fakeGraderLLM{err: errors.New("LLM must not be called for objective answers")}
			g := newTestGrader(pool, llm)
			rows, err := g.gradeBatch(ctx)
			if err != nil {
				t.Fatal(err)
			}
			row := findRow(rows, attemptID)
			if row == nil {
				t.Fatal("synced attempt not queued")
			}
			for range 2 {
				if err := g.gradeOne(ctx, *row); err != nil {
					t.Fatal(err)
				}
			}
			var correct bool
			var gradedBy, state string
			if err := pool.QueryRow(ctx, `SELECT a.is_correct,a.graded_by,s.status::text
				FROM practice_attempts a JOIN practice_items i ON i.id=a.item_id JOIN practice_sets s ON s.id=i.set_id
				WHERE a.id=$1 AND s.id=$2`, attemptID, setID).Scan(&correct, &gradedBy, &state); err != nil {
				t.Fatal(err)
			}
			var events int
			if err := pool.QueryRow(ctx, `SELECT count(*) FROM outbox_events WHERE event_type='practice.graded' AND payload->>'attempt_id'=$1`, attemptID.String()).Scan(&events); err != nil {
				t.Fatal(err)
			}
			if correct != tc.correct || gradedBy != "AUTO" || state != "FINISHED" || llm.taskType != "" || events != 1 {
				t.Fatalf("correct=%v by=%s state=%s llm=%s events=%d", correct, gradedBy, state, llm.taskType, events)
			}
		})
	}
}

func TestConcurrentGradesSerializeBeforeFinalizing(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	cfg, err := pgxpool.ParseConfig(smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	app := "grading-regression-" + uuid.NewString()
	cfg.ConnConfig.RuntimeParams["application_name"] = app
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	first, setID, _, uid := insertPendingAttempt(t, ctx, pool)
	var second uuid.UUID
	if err := pool.QueryRow(ctx, `WITH item AS (
		INSERT INTO practice_items(set_id,problem_id,seq)
		SELECT i.set_id,i.problem_id,2 FROM practice_items i JOIN practice_attempts a ON a.item_id=i.id WHERE a.id=$1
		RETURNING id,problem_id)
		INSERT INTO practice_attempts(id,item_id,problem_id,user_id,user_answer)
		SELECT gen_random_uuid(),id,problem_id,$2,'Second answer' FROM item RETURNING id`, first, uid).Scan(&second); err != nil {
		t.Fatal(err)
	}
	rows, err := sqlcdb.New(pool).ListPendingAttempts(ctx, 1000)
	if err != nil {
		t.Fatal(err)
	}
	blocker, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer blocker.Rollback(ctx)
	if _, err := sqlcdb.New(blocker).GetPracticeSetForUpdate(ctx, sqlcdb.GetPracticeSetForUpdateParams{ID: setID, UserID: uid}); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 2)
	for _, id := range []uuid.UUID{first, second} {
		row := findRow(rows, id)
		if row == nil {
			t.Fatal("pending attempt missing")
		}
		g := newTestGrader(pool, &fakeGraderLLM{content: `{"is_correct":true}`})
		go func(row sqlcdb.ListPendingAttemptsRow) { done <- g.gradeOne(ctx, row) }(*row)
	}
	deadline := time.Now().Add(3 * time.Second)
	for {
		var waiting int
		if err := pool.QueryRow(ctx, `SELECT count(*) FROM pg_stat_activity WHERE application_name=$1 AND wait_event_type='Lock'`, app).Scan(&waiting); err != nil {
			t.Fatal(err)
		}
		if waiting == 2 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("both graders must acquire the set lock before writing attempts")
		}
		time.Sleep(10 * time.Millisecond)
	}
	if err := blocker.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err := <-done; err != nil {
			t.Fatal(err)
		}
	}
	var state string
	var score float64
	if err := pool.QueryRow(ctx, `SELECT status::text,score FROM practice_sets WHERE id=$1`, setID).Scan(&state, &score); err != nil {
		t.Fatal(err)
	}
	if state != "FINISHED" || score != 100 {
		t.Fatalf("concurrent grades left state=%s score=%v", state, score)
	}
}

func TestReconcileDrainedSetsKeepsIncompleteSyncPending(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	for _, incomplete := range []bool{false, true} {
		attempt, setID, _, _ := insertPendingAttempt(t, ctx, pool)
		if _, err := pool.Exec(ctx, `UPDATE practice_attempts SET is_correct=true,graded_by='LLM' WHERE id=$1`, attempt); err != nil {
			t.Fatal(err)
		}
		if incomplete {
			if _, err := pool.Exec(ctx, `INSERT INTO practice_items(set_id,problem_id,seq)
				SELECT set_id,problem_id,2 FROM practice_items WHERE set_id=$1`, setID); err != nil {
				t.Fatal(err)
			}
		}
		g := newTestGrader(pool, nil)
		g.reconcileSets(ctx)
		var state string
		if err := pool.QueryRow(ctx, `SELECT status::text FROM practice_sets WHERE id=$1`, setID).Scan(&state); err != nil {
			t.Fatal(err)
		}
		want := "FINISHED"
		if incomplete {
			want = "IN_PROGRESS"
		}
		if state != want {
			t.Fatalf("incomplete=%v: state=%s, want %s", incomplete, state, want)
		}
	}
}
