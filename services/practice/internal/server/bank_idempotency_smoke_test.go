package server

import (
	"context"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	knowledgev1 "github.com/phantommatthew/mathematics/gen/knowledge/v1"
	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
)

type unavailableSnapshotter struct{ calls int }

func (s *unavailableSnapshotter) GetContentSnapshot(context.Context, uuid.UUID, *knowledgev1.GetContentSnapshotRequest) (*knowledgev1.GetContentSnapshotResponse, error) {
	s.calls++
	return nil, status.Error(codes.FailedPrecondition, "BANK_CONTENT_UNAVAILABLE")
}

func TestBankReplayReturnsExistingSetWithoutSnapshotSmoke(t *testing.T) {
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
	uid, setID, requestID, paperID := uuid.New(), uuid.New(), uuid.New(), uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users(id) VALUES($1)`, uid); err != nil {
		t.Fatal(err)
	}
	payload := []byte(`{"paper_id":"` + paperID.String() + `","paper_revision":3}`)
	if _, err := pool.Exec(ctx, `INSERT INTO practice_sets
		(id,user_id,source,status,total_count,bank_paper_id,bank_paper_revision,bank_request_id,bank_request_payload)
		VALUES($1,$2,'BANK','READY',1,$3,3,$4,$5)`, setID, uid, paperID, requestID, payload); err != nil {
		t.Fatal(err)
	}
	snapshots := &unavailableSnapshotter{}
	srv := NewPracticeServer(pool, nil, WithContentSnapshotter(snapshots))
	req := &practicev1.CreatePracticeSetRequest{
		Source: practicev1.PracticeSource_BANK, BankPaperId: paperID.String(), BankPaperRevision: 3, BankRequestId: requestID.String(),
	}
	resp, err := srv.createBankPracticeSet(ctx, uid, req)
	if err != nil || resp.SetId != setID.String() || snapshots.calls != 0 {
		t.Fatalf("replay must return the existing set without a snapshot: resp=%+v calls=%d err=%v", resp, snapshots.calls, err)
	}
	req.BankPaperRevision = 4
	if _, err := srv.createBankPracticeSet(ctx, uid, req); status.Code(err) != codes.AlreadyExists || snapshots.calls != 0 {
		t.Fatalf("conflicting replay must be rejected before snapshot: calls=%d err=%v", snapshots.calls, err)
	}
}
