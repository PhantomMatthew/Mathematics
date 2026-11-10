package content

import (
	"context"
	"errors"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

func TestSnapshotKeepsFixedPublishedRevisionsUntilWithdrawalSmoke(t *testing.T) {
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
	var table *string
	if err := pool.QueryRow(ctx, `SELECT to_regclass('knowledge_content_documents')::text`).Scan(&table); err != nil {
		t.Fatal(err)
	}
	if table == nil {
		t.Skip("content platform migration is not applied")
	}

	const subjectID = 32096
	author, learner := uuid.New(), uuid.New()
	problemID, paperID := uuid.New(), uuid.New()
	cleanup := func() {
		if _, err := pool.Exec(ctx, `DELETE FROM knowledge_content_documents WHERE id=ANY($1::uuid[])`, []uuid.UUID{problemID, paperID}); err != nil {
			t.Error(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM users WHERE id=ANY($1::uuid[])`, []uuid.UUID{author, learner}); err != nil {
			t.Error(err)
		}
		if _, err := pool.Exec(ctx, `DELETE FROM subjects WHERE id=$1 AND name='snapshot-smoke'`, subjectID); err != nil {
			t.Error(err)
		}
	}
	var name string
	err = pool.QueryRow(ctx, `SELECT name FROM subjects WHERE id=$1`, subjectID).Scan(&name)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		t.Fatal(err)
	}
	if err == nil && name != "snapshot-smoke" {
		t.Fatalf("subject %d belongs to %q", subjectID, name)
	}
	if _, err := pool.Exec(ctx, `DELETE FROM knowledge_content_documents WHERE subject_id=$1`, subjectID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `DELETE FROM subjects WHERE id=$1 AND name='snapshot-smoke'`, subjectID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects(id,name) VALUES($1,'snapshot-smoke')`, subjectID); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(cleanup)
	if _, err := pool.Exec(ctx, `INSERT INTO users(id,grade) VALUES($1,8),($2,8)`, author, learner); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO knowledge_content_documents
		(id,author_id,current_revision,published_revision,kind,subject_id)
		VALUES($1,$2,2,2,'problem',$3),($4,$2,2,2,'paper',$3)`, problemID, author, subjectID, paperID); err != nil {
		t.Fatal(err)
	}
	for revision := 1; revision <= 2; revision++ {
		problem := []byte(`{"title":"problem","parts":[{"max_score":5}]}`)
		paper := []byte(`{"title":"paper-v` + string(rune('0'+revision)) + `","duration_minutes":60,"sections":[{"title":"section","items":[{"content_id":"` + problemID.String() + `","revision":1}]}]}`)
		if _, err := pool.Exec(ctx, `INSERT INTO knowledge_content_revisions(content_id,revision,status,payload)
			VALUES($1,$2,'published',$3),($4,$2,'published',$5)`, problemID, revision, problem, paperID, paper); err != nil {
			t.Fatal(err)
		}
	}

	result, err := Snapshot(ctx, pool, learner, SnapshotRequest{PaperID: paperID.String(), PaperRevision: 1, MetadataOnly: true})
	if err != nil {
		t.Fatalf("fixed published revisions must remain readable: %v", err)
	}
	if result.Paper == nil || result.Paper.Title != "paper-v1" || len(result.Problems) != 1 || result.Problems[0].Revision != 1 {
		t.Fatalf("wrong fixed snapshot: %+v", result)
	}

	if _, err := pool.Exec(ctx, `UPDATE knowledge_content_documents SET published_revision=NULL WHERE id=$1`, problemID); err != nil {
		t.Fatal(err)
	}
	if _, err := Snapshot(ctx, pool, learner, SnapshotRequest{PaperID: paperID.String(), PaperRevision: 1, MetadataOnly: true}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("withdrawn problem must invalidate its papers: %v", err)
	}
	if _, err := pool.Exec(ctx, `UPDATE knowledge_content_documents SET published_revision=2 WHERE id=$1`, problemID); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `UPDATE knowledge_content_documents SET published_revision=NULL WHERE id=$1`, paperID); err != nil {
		t.Fatal(err)
	}
	if _, err := Snapshot(ctx, pool, learner, SnapshotRequest{PaperID: paperID.String(), PaperRevision: 1, MetadataOnly: true}); status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("withdrawn paper must invalidate its historical revisions: %v", err)
	}
}
