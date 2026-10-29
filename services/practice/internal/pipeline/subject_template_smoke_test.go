package pipeline

import (
	"context"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/services/practice/internal/prompts"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

func TestSubjectGenerationPersistenceSmoke(t *testing.T) {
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
	tx, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	task := newTask(0)
	task.TemplateID = pgtype.Text{String: "subject_variant", Valid: true}
	if _, err := tx.Exec(ctx, `INSERT INTO subjects(id,name) VALUES (22224,'pipeline-english') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	if _, err := tx.Exec(ctx, `INSERT INTO users(id,phone) VALUES ($1,$2)`, task.UserID, "p"+task.UserID.String()[:10]); err != nil {
		t.Fatal(err)
	}
	if _, err := tx.Exec(ctx, `INSERT INTO mistakes(id,user_id,subject_id,content) VALUES ($1,$2,22224,'{"stem_text":"原题"}')`,
		task.MistakeID, task.UserID); err != nil {
		t.Fatal(err)
	}
	if _, err := tx.Exec(ctx, `INSERT INTO generation_tasks(id,user_id,mistake_id,gen_type,count,status)
			VALUES ($1,$2,$3,'VARIANT',1,'GENERATING')`, task.ID, task.UserID, task.MistakeID); err != nil {
		t.Fatal(err)
	}
	v := prompts.Variant{Stem: "Complete the sentence using the correct capitalization.", Answer: "Polish", Solution: "Use a capital initial."}
	llm := &fakeLLM{genResponse: genResponse(v), verifyAnswers: map[string]string{v.Stem: v.Answer}}
	p := New(sqlcdb.New(tx), llm, fakeMistakes{subjectID: 22224, content: []byte(`{"stem_text":"Complete an English sentence."}`)}, nil).
		WithSubjectProvider(fakeSubjects{name: "英语"})
	if err := p.ProcessTask(ctx, task); err != nil {
		t.Fatal(err)
	}
	var subject int16
	var answer, status string
	if err := tx.QueryRow(ctx, `SELECT p.subject_id,p.content->>'answer',t.status FROM generated_problems p
			JOIN generation_tasks t ON t.id=p.task_id WHERE t.id=$1`, task.ID).Scan(&subject, &answer, &status); err != nil {
		t.Fatal(err)
	}
	if subject != 22224 || answer != v.Answer || status != "DONE" {
		t.Fatalf("subject generation persistence mismatch: %d %q %q", subject, answer, status)
	}
}

func TestSubjectTemplateSelectionSmoke(t *testing.T) {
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
	tx, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	if _, err := tx.Exec(ctx, `INSERT INTO subjects(id,name) VALUES (22222,'template-subject'),(22223,'template-other')
		ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	id := "subject-test-" + uuid.NewString()[:8]
	if _, err := tx.Exec(ctx, `INSERT INTO prompt_templates(id,version,subject_id,gen_type,content,enabled) VALUES
		($1,1,NULL,'VARIANT','generic',true),
		($1,2,22222,'VARIANT','matching-subject',true),
		($1,3,22223,'VARIANT','other-subject',true)`, id); err != nil {
		t.Fatal(err)
	}
	q := sqlcdb.New(tx)
	for _, tc := range []struct {
		subject int16
		content string
	}{{22222, "matching-subject"}, {22223, "other-subject"}, {1, "generic"}} {
		template, err := q.GetLatestSubjectTemplate(ctx, sqlcdb.GetLatestSubjectTemplateParams{
			ID: id, SubjectID: pgtype.Int2{Int16: tc.subject, Valid: true},
		})
		if err != nil {
			t.Fatal(err)
		}
		if template.Content != tc.content {
			t.Errorf("subject %d selected %q instead of %q", tc.subject, template.Content, tc.content)
		}
	}
}
