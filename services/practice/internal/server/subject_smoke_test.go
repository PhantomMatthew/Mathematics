package server_test

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

type smokeSubjectProfiles struct {
	names map[int16]string
}

func (s smokeSubjectProfiles) GetSubjectProfile(_ context.Context, _ uuid.UUID, id int16) (subjectprofile.Profile, error) {
	name := s.names[id]
	if name == "" {
		name = "数学"
	}
	return subjectprofile.Default().Resolve(id, name), nil
}

func TestSubmitAnswersRoutesEachSubject(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	var englishID int16
	if err := pool.QueryRow(ctx, `INSERT INTO subjects(id,name) VALUES (22331,'英语')
		ON CONFLICT (name) DO UPDATE SET name=EXCLUDED.name RETURNING id`).Scan(&englishID); err != nil {
		t.Fatal(err)
	}
	uid := uuid.New()
	setID, englishItem, mathItem, _ := setupMixedSet(t, ctx, pool, uid)
	if _, err := pool.Exec(ctx, `UPDATE generated_problems SET subject_id=$2,
		content='{"stem_text":"Complete the word with correct capitalization","answer":"Polish","analysis":"Keep the capital letter"}'
		WHERE id=(SELECT problem_id FROM practice_items WHERE id=$1)`, englishItem, englishID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `UPDATE generated_problems SET content='{"stem_text":"计算","answer":"42","analysis":"计算"}'
		WHERE id=(SELECT problem_id FROM practice_items WHERE id=$1)`, mathItem); err != nil {
		t.Fatal(err)
	}
	srv := server.NewPracticeServer(pool, nil, server.WithSubjectProvider(smokeSubjectProfiles{
		names: map[int16]string{englishID: "英语"},
	}))
	resp, err := srv.SubmitAnswers(auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid}),
		&practicev1.SubmitAnswersRequest{SetId: setID.String(), Answers: []*practicev1.Answer{
			{ItemId: englishItem.String(), UserAnswer: "polish"},
			{ItemId: mathItem.String(), UserAnswer: "答案：42。"},
		}})
	if err != nil {
		t.Fatal(err)
	}
	if resp.GradedAuto != 1 || resp.PendingLlm != 1 {
		t.Fatalf("mixed-subject grading: %+v", resp)
	}
	var englishPending bool
	if err := pool.QueryRow(ctx, `SELECT is_correct IS NULL FROM practice_attempts WHERE item_id=$1`, englishItem).
		Scan(&englishPending); err != nil || !englishPending {
		t.Fatalf("English capitalization answer was normalized/auto-graded: pending=%v err=%v", englishPending, err)
	}
}

func TestSubmitAnswersNonmathOptionsRemainAutomatic(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	uid := uuid.New()
	setID, item, _, _ := setupMixedSet(t, ctx, pool, uid)
	if _, err := pool.Exec(ctx, `UPDATE generated_problems SET
		content='{"stem_text":"Select the correct word","options":[{"key":"A","text":"is"},{"key":"B","text":"are"}],"answer":"B","analysis":"Plural subject"}'
		WHERE id=(SELECT problem_id FROM practice_items WHERE id=$1)`, item); err != nil {
		t.Fatal(err)
	}
	srv := server.NewPracticeServer(pool, nil, server.WithSubjectProvider(smokeSubjectProfiles{
		names: map[int16]string{1: "英语"},
	}))
	resp, err := srv.SubmitAnswers(auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid}),
		&practicev1.SubmitAnswersRequest{SetId: setID.String(), Answers: []*practicev1.Answer{
			{ItemId: item.String(), UserAnswer: "答案：b"},
		}})
	if err != nil {
		t.Fatal(err)
	}
	if resp.GradedAuto != 1 || resp.PendingLlm != 0 {
		t.Fatalf("nonmath option must remain automatic even when subject ID is 1: %+v", resp)
	}
}
