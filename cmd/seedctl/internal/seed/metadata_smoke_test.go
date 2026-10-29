package seed_test

import (
	"context"
	"encoding/json"
	"os"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/cmd/seedctl/internal/seed"
)

func TestCurriculumMetadataImportSmoke(t *testing.T) {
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
	catalogLock(t, ctx, pool)
	cleanSmokeNamespace(t, ctx, pool)
	t.Cleanup(func() { cleanSmokeNamespace(t, ctx, pool) })
	if _, err := pool.Exec(ctx, `INSERT INTO subjects(id,name) VALUES($1,'seedctl-smoke')`, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	writeSmokeSeed(t, dir, "Metadata smoke")
	ds := loadSmokeDataset(t, dir)
	ds.Curricula[0].Synthesized = false
	ds.Curricula[0].Stage = "junior"
	ds.Curricula[0].Version = "1.0.0-draft"
	ds.Curricula[0].CourseScope = "mixed"
	first, err := seed.Apply(ctx, pool, ds, false)
	if err != nil {
		t.Fatal(err)
	}
	var id int16
	var raw []byte
	if err := pool.QueryRow(ctx, `SELECT id,metadata FROM curricula WHERE subject_id=$1`, smokeSubjectID).Scan(&id, &raw); err != nil {
		t.Fatal(err)
	}
	var metadata map[string]any
	if err := json.Unmarshal(raw, &metadata); err != nil || metadata["version"] != "1.0.0-draft" || metadata["review_status"] != "draft" {
		t.Fatalf("stored metadata: %s (%v)", raw, err)
	}
	repeated, err := seed.Apply(ctx, pool, ds, false)
	if err != nil || repeated.VersionBumped || repeated.Version != first.Version {
		t.Fatalf("repeated import must not advance version: %+v %v", repeated, err)
	}
	ds.Curricula[0].Version = "1.1.0-draft"
	changed, err := seed.Apply(ctx, pool, ds, false)
	if err != nil || !changed.VersionBumped || changed.Version != first.Version+1 || changed.ChangesLogged != 1 {
		t.Fatalf("metadata-only update: %+v %v", changed, err)
	}
	var nextID int16
	if err := pool.QueryRow(ctx, `SELECT id,metadata FROM curricula WHERE subject_id=$1`, smokeSubjectID).Scan(&nextID, &raw); err != nil {
		t.Fatal(err)
	}
	if nextID != id {
		t.Fatal("metadata update must preserve curriculum identity")
	}
	if err := json.Unmarshal(raw, &metadata); err != nil || metadata["version"] != "1.1.0-draft" {
		t.Fatalf("metadata update lost: %s (%v)", raw, err)
	}
	ds.Edges[0].ReviewedBy = "ai-draft-pending-teacher-review"
	if _, err := pool.Exec(ctx, `UPDATE knowledge_edges SET reviewed=true,reviewed_by=$1
		WHERE from_kp IN (SELECT id FROM knowledge_points WHERE subject_id=$2)`, ds.Edges[0].ReviewedBy, smokeSubjectID); err != nil {
		t.Fatal(err)
	}
	demoted, err := seed.Apply(ctx, pool, ds, false)
	if err != nil || demoted.EdgesUpdated != 1 || demoted.ChangesLogged != 1 {
		t.Fatalf("pending-review edge must be demoted and logged: %+v %v", demoted, err)
	}
	var reviewed bool
	if err := pool.QueryRow(ctx, `SELECT reviewed FROM knowledge_edges WHERE
		from_kp IN (SELECT id FROM knowledge_points WHERE subject_id=$1)`, smokeSubjectID).Scan(&reviewed); err != nil || reviewed {
		t.Fatalf("pending placeholder still approves an edge: %v %v", reviewed, err)
	}
}
