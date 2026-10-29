package worker

import (
	"context"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
)

type workerSubjectProfiles struct {
	name string
}

func (s workerSubjectProfiles) GetSubjectProfile(_ context.Context, _ uuid.UUID, id int16) (subjectprofile.Profile, error) {
	name := s.name
	if name == "" {
		name = "数学"
	}
	return subjectprofile.Default().Resolve(id, name), nil
}

func TestGraderUsesSubjectProfile(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	attempt, _, _, _ := insertPendingAttempt(t, ctx, pool)
	llm := &fakeGraderLLM{content: `{"is_correct":false,"comment":"必须保留专有名词的首字母大写"}`}
	g := newTestGrader(pool, llm).WithSubjectProvider(workerSubjectProfiles{name: "英语"})
	rows, err := g.gradeBatch(ctx)
	if err != nil {
		t.Fatal(err)
	}
	row := findRow(rows, attempt)
	if row == nil {
		t.Fatal("attempt missing")
	}
	if err := g.gradeOne(ctx, *row); err != nil {
		t.Fatal(err)
	}
	profile := subjectprofile.Default().Resolve(1, "英语")
	if !strings.Contains(llm.system, "英语") || !strings.Contains(llm.user, profile.GradingInstructions) {
		t.Fatalf("grader ignored per-problem policy: %s\n%s", llm.system, llm.user)
	}
}
