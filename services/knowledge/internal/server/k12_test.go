package server_test

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/services/knowledge/internal/server"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestK12RejectsInvalidStageBeforeDatabaseAccess(t *testing.T) {
	srv := server.NewKnowledgeServer(nil, nil)
	ctx := auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uuid.New()})
	_, err := srv.ListCurricula(ctx, &knowledgev1.ListCurriculaRequest{Stage: "college"})
	if status.Code(err) != codes.InvalidArgument {
		t.Fatalf("invalid curriculum stage: %v", err)
	}
	_, err = srv.GetTree(ctx, &knowledgev1.GetTreeRequest{SubjectId: 1, Stage: "college"})
	if status.Code(err) != codes.InvalidArgument {
		t.Fatalf("invalid tree stage: %v", err)
	}
}

func TestK12CurriculumSmoke(t *testing.T) {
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
	catalogLock(t, ctx, pool)
	uid := uuid.New()
	var sid int16
	err = pool.QueryRow(ctx, `INSERT INTO subjects(id,name)
		SELECT n::smallint, $1 FROM generate_series(30000,30999) n
		WHERE NOT EXISTS (SELECT 1 FROM subjects WHERE id=n) ORDER BY n LIMIT 1 RETURNING id`,
		"k12-"+uid.String()[:8]).Scan(&sid)
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		for _, query := range []string{
			"DELETE FROM user_curricula WHERE user_id=$1",
			"DELETE FROM users WHERE id=$1",
		} {
			if _, err := pool.Exec(ctx, query, uid); err != nil {
				t.Error(err)
			}
		}
		for _, query := range []string{
			"DELETE FROM knowledge_points WHERE subject_id=$1",
			"DELETE FROM curricula WHERE subject_id=$1",
			"DELETE FROM subjects WHERE id=$1",
		} {
			if _, err := pool.Exec(ctx, query, sid); err != nil {
				t.Error(err)
			}
		}
	}()
	if _, err := pool.Exec(ctx, "INSERT INTO users(id,grade) VALUES($1,3)", uid); err != nil {
		t.Fatal(err)
	}
	ids := make(map[string]int16)
	for _, stage := range []string{"primary", "junior", "senior"} {
		var id int16
		err := pool.QueryRow(ctx, `INSERT INTO curricula(subject_id,code,name,stage,metadata)
			VALUES($1,$2,$2,$3,'{"version":"1-draft","review_status":"draft","course_scope":"mixed"}') RETURNING id`, sid, stage+"-framework", stage).Scan(&id)
		if err != nil {
			t.Fatal(err)
		}
		ids[stage] = id
		if _, err := pool.Exec(ctx, `INSERT INTO knowledge_points(subject_id,name,level,curriculum_id)
			VALUES($1,$2,1,$3)`, sid, stage, id); err != nil {
			t.Fatal(err)
		}
	}
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	srv := server.NewKnowledgeServer(pool, fakeStats{})
	profile, err := srv.GetSubjectProfile(sctx, &knowledgev1.GetSubjectProfileRequest{SubjectId: int32(sid)})
	if err != nil || !strings.Contains(profile.GetGenerationInstructions(), "grades 1-6") {
		t.Fatalf("profile must use grade without selection: %v %v", profile, err)
	}
	if _, err := srv.SetUserCurriculum(sctx, &knowledgev1.SetUserCurriculumRequest{
		SubjectId: int32(sid), CurriculumId: int32(ids["junior"]),
	}); err != nil {
		t.Fatal(err)
	}
	for _, stage := range []string{"primary", "junior", "senior"} {
		list, err := srv.ListCurricula(sctx, &knowledgev1.ListCurriculaRequest{SubjectId: int32(sid), Stage: stage})
		if err != nil || len(list.GetCurricula()) != 1 || list.Curricula[0].Stage != stage {
			t.Fatalf("%s list: %v %v", stage, list, err)
		}
		m := list.Curricula[0].GetMetadata()
		if m.GetVersion() != "1-draft" || m.GetReviewStatus() != "draft" || m.GetCourseScope() != "mixed" {
			t.Fatalf("publication metadata lost: %+v", m)
		}
		tree, err := srv.GetTree(sctx, &knowledgev1.GetTreeRequest{SubjectId: int32(sid), Stage: stage})
		if err != nil || len(tree.GetNodes()) != 1 || tree.Nodes[0].Kp.Name != stage {
			t.Fatalf("%s tree: %v %v", stage, tree, err)
		}
	}
	_, err = srv.GetTree(sctx, &knowledgev1.GetTreeRequest{
		SubjectId: int32(sid), Stage: "primary", CurriculumId: int32(ids["junior"]),
	})
	if status.Code(err) != codes.InvalidArgument {
		t.Fatalf("mismatched explicit stage: %v", err)
	}
	selections, err := srv.GetUserCurricula(sctx, &knowledgev1.GetUserCurriculaRequest{})
	if err != nil || len(selections.GetSelections()) != 1 || selections.Selections[0].CurriculumId != int32(ids["junior"]) {
		t.Fatalf("filter must not mutate saved selection: %v %v", selections, err)
	}
	profile, err = srv.GetSubjectProfile(sctx, &knowledgev1.GetSubjectProfileRequest{SubjectId: int32(sid)})
	if err != nil || !strings.Contains(profile.GetGenerationInstructions(), "grades 7-9") {
		t.Fatalf("selected curriculum must override profile grade: %v %v", profile, err)
	}
	snapshot, err := srv.CatalogPull(sctx, &knowledgev1.CatalogPullRequest{})
	if err != nil {
		t.Fatal(err)
	}
	var data struct {
		Curricula []struct {
			ID       int16 `json:"id"`
			Metadata struct {
				Version string `json:"version"`
			} `json:"metadata"`
		} `json:"curricula"`
	}
	if err := json.Unmarshal(snapshot.Payload, &data); err != nil {
		t.Fatal(err)
	}
	found := false
	for _, c := range data.Curricula {
		if c.ID == ids["primary"] {
			found = c.Metadata.Version == "1-draft"
		}
	}
	if !found {
		t.Fatal("full catalog snapshot lost curriculum metadata")
	}
}
