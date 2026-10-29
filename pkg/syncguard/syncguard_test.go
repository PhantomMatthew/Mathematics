package syncguard

import (
	"context"
	"fmt"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestPullWaitsForEarlierAllocation(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	name := "sync_guard_" + uuid.New().String()[:8]
	if _, err := pool.Exec(ctx, "CREATE SEQUENCE "+name); err != nil {
		t.Fatal(err)
	}
	defer pool.Exec(context.Background(), "DROP SEQUENCE "+name)
	table := name + "_rows"
	if _, err := pool.Exec(ctx, "CREATE TABLE "+table+"(sync_seq bigint DEFAULT guarded_sync_seq('"+name+"'))"); err != nil {
		t.Fatal(err)
	}
	defer pool.Exec(context.Background(), "DROP TABLE "+table)
	for _, commit := range []bool{true, false} {
		t.Run(map[bool]string{true: "commit", false: "rollback"}[commit], func(t *testing.T) {
			if _, err := pool.Exec(ctx, "TRUNCATE "+table); err != nil {
				t.Fatal(err)
			}
			tx, err := pool.Begin(ctx)
			if err != nil {
				t.Fatal(err)
			}
			defer tx.Rollback(context.Background())
			var earlier, later int64
			if err := tx.QueryRow(ctx, "INSERT INTO "+table+" DEFAULT VALUES RETURNING sync_seq").Scan(&earlier); err != nil {
				t.Fatal(err)
			}
			if err := pool.QueryRow(ctx, "INSERT INTO "+table+" DEFAULT VALUES RETURNING sync_seq").Scan(&later); err != nil {
				t.Fatal(err)
			}
			if later <= earlier {
				t.Fatal("second writer must allocate and commit a later sequence")
			}
			done := make(chan error, 1)
			started := make(chan struct{})
			go func() {
				close(started)
				pull, _, err := BeginPull(ctx, pool, name, "user_data")
				if err == nil {
					defer pull.Rollback(context.Background())
					var visible int64
					var count int
					err = pull.QueryRow(ctx, "SELECT max(sync_seq),count(*) FROM "+table).Scan(&visible, &count)
					expected := 1
					if commit {
						expected = 2
					}
					if err == nil && (visible != later || count != expected) {
						err = fmt.Errorf("visible cursor=%d count=%d, want cursor=%d count=%d", visible, count, later, expected)
					}
				}
				done <- err
			}()
			<-started
			select {
			case err := <-done:
				t.Fatalf("pull passed an uncommitted allocation: %v", err)
			case <-time.After(100 * time.Millisecond):
			}
			if commit {
				err = tx.Commit(ctx)
			} else {
				err = tx.Rollback(ctx)
			}
			if err != nil {
				t.Fatal(err)
			}
			if err := <-done; err != nil {
				t.Fatal(err)
			}
		})
	}
}
