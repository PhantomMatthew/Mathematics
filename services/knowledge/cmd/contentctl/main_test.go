package main

import (
	"context"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestUpsertContentPreservesPublishedRevision(t *testing.T) {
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
	author, id := uuid.New(), uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users(id) VALUES($1)`, author); err != nil {
		t.Fatal(err)
	}
	defer pool.Exec(ctx, `DELETE FROM users WHERE id=$1`, author)

	tx, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if err := upsertContent(ctx, tx, id.String(), author, "problem", 1, []byte(`{"title":"published"}`), false); err != nil {
		t.Fatal(err)
	}
	if _, err := tx.Exec(ctx, `UPDATE knowledge_content_documents SET published_revision=1 WHERE id=$1`, id); err != nil {
		t.Fatal(err)
	}
	if _, err := tx.Exec(ctx, `UPDATE knowledge_content_revisions SET status='published' WHERE content_id=$1 AND revision=1`, id); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}

	tx, err = pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if err := upsertContent(ctx, tx, id.String(), author, "problem", 1, []byte(`{"title":"pending review"}`), true); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}

	var current, published int
	var oldTitle, newTitle, newStatus string
	if err := pool.QueryRow(ctx, `SELECT d.current_revision,d.published_revision,
		(SELECT payload->>'title' FROM knowledge_content_revisions WHERE content_id=d.id AND revision=1),
		(SELECT payload->>'title' FROM knowledge_content_revisions WHERE content_id=d.id AND revision=2),
		(SELECT status FROM knowledge_content_revisions WHERE content_id=d.id AND revision=2)
		FROM knowledge_content_documents d WHERE d.id=$1`, id).
		Scan(&current, &published, &oldTitle, &newTitle, &newStatus); err != nil {
		t.Fatal(err)
	}
	if current != 2 || published != 1 || oldTitle != "published" || newTitle != "pending review" || newStatus != "in_review" {
		t.Fatalf("published content was overwritten: current=%d published=%d old=%q new=%q status=%q", current, published, oldTitle, newTitle, newStatus)
	}

	tx, err = pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if err := upsertContent(ctx, tx, id.String(), author, "problem", 1, []byte(`{"title":"pending review"}`), true); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	if err := pool.QueryRow(ctx, `SELECT current_revision FROM knowledge_content_documents WHERE id=$1`, id).Scan(&current); err != nil {
		t.Fatal(err)
	}
	if current != 2 {
		t.Fatalf("idempotent import created revision %d", current)
	}
}
