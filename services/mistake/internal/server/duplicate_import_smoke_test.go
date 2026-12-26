package server_test

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
	"google.golang.org/protobuf/types/known/timestamppb"
)

func duplicateImportCandidate(t *testing.T, pool *pgxpool.Pool, uid uuid.UUID, subject int, stem, source string) string {
	t.Helper()
	id := uuid.NewString()
	content, _ := json.Marshal(map[string]any{"stem_text": stem, "images": []string{"owned/image/" + id}})
	if _, err := pool.Exec(context.Background(), `INSERT INTO mistakes(id,user_id,subject_id,content,source,ocr_status)
		VALUES($1,$2,$3,$4,$5,'RECOGNIZING')`, id, uid, subject, content, source); err != nil {
		t.Fatal(err)
	}
	return id
}

func confirmDuplicateImport(t *testing.T, srv *server.MistakeServer, uid uuid.UUID, id, stem string) *mistakev1.Mistake {
	t.Helper()
	confirmed, err := srv.ConfirmOcr(smokeCtx(uid), &mistakev1.ConfirmOcrRequest{
		Id: id, Content: &commonv1.ProblemContent{StemText: stem, Answer: "42"}, Accepted: true,
	})
	if err != nil {
		t.Fatalf("ConfirmOcr(%s): %v", id, err)
	}
	return confirmed
}

func TestConfirmOcrDuplicateImportSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	if _, err := pool.Exec(context.Background(), `INSERT INTO subjects(id,name) VALUES(2,'去重测试学科') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	srv := server.NewMistakeServer(pool)
	ctx := context.Background()

	existing := duplicateImportCandidate(t, pool, uid, 1, "X + 1 = 2", "MANUAL")
	candidate := duplicateImportCandidate(t, pool, uid, 1, "待识别", "capture")
	confirmed := confirmDuplicateImport(t, srv, uid, candidate, " x+\n 1=2 ")
	if confirmed.Id != existing {
		t.Fatalf("duplicate confirmation returned %s, want existing %s", confirmed.Id, existing)
	}
	var discarded bool
	if err := pool.QueryRow(ctx, `SELECT deleted_at IS NOT NULL FROM mistakes WHERE id=$1`, candidate).Scan(&discarded); err != nil {
		t.Fatal(err)
	}
	if !discarded {
		t.Fatal("duplicate OCR candidate was not discarded")
	}
	var sideEffects bool
	if err := pool.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM review_plans WHERE mistake_id=$1)
		OR EXISTS(SELECT 1 FROM outbox_events WHERE event_type=$2 AND payload->>'mistake_id'=$1::text)`,
		candidate, eventbus.TopicMistakeConfirmed).Scan(&sideEffects); err != nil {
		t.Fatal(err)
	}
	if sideEffects {
		t.Fatal("duplicate OCR candidate created a review plan or confirmation event")
	}

	differentSubject := duplicateImportCandidate(t, pool, uid, 2, "待识别", "capture")
	if got := confirmDuplicateImport(t, srv, uid, differentSubject, "x+1=2").Id; got != differentSubject {
		t.Fatalf("same stem in another subject was rejected: %s", got)
	}

	variant := duplicateImportCandidate(t, pool, uid, 1, "variant-only", "PRACTICE_VARIANT")
	variantCandidate := duplicateImportCandidate(t, pool, uid, 1, "待识别", "capture")
	if got := confirmDuplicateImport(t, srv, uid, variantCandidate, " variant only ").Id; got != variantCandidate {
		t.Fatalf("generated variant blocked import: existing=%s new=%s returned=%s", variant, variantCandidate, got)
	}

	first := duplicateImportCandidate(t, pool, uid, 1, "待识别", "capture")
	second := duplicateImportCandidate(t, pool, uid, 1, "待识别", "capture")
	if got := confirmDuplicateImport(t, srv, uid, first, "same batch").Id; got != first {
		t.Fatalf("first batch item was not imported: %s", got)
	}
	if got := confirmDuplicateImport(t, srv, uid, second, " same\nbatch ").Id; got != first {
		t.Fatalf("second batch item did not resolve to first import: %s", got)
	}

	directID := uuid.NewString()
	push, err := srv.SyncPush(smokeCtx(uid), &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{{
		MutationId: uuid.NewString(), EntityType: "mistake", EntityId: directID, Op: "create",
		ClientUpdatedAt: timestamppb.Now(),
		Payload:         json.RawMessage(`{"subject_id":1,"content":{"stem_text":" same batch "},"kp_ids":[],"tag_ids":[]}`),
	}}})
	if err != nil {
		t.Fatal(err)
	}
	result := push.Results[0]
	if result.Status != "duplicate" || result.Code != "DUPLICATE_MISTAKE" || result.EntityId != first {
		t.Fatalf("direct duplicate result: %+v", result)
	}
	var serverVersion struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(result.ServerVersion, &serverVersion); err != nil || serverVersion.ID != first {
		t.Fatalf("duplicate server version: %s, %v", result.ServerVersion, err)
	}
	var inserted bool
	if err := pool.QueryRow(ctx, `SELECT EXISTS(SELECT 1 FROM mistakes WHERE id=$1)`, directID).Scan(&inserted); err != nil {
		t.Fatal(err)
	}
	if inserted {
		t.Fatal("direct duplicate was inserted")
	}

	otherUser := smokeUser(t, pool)
	otherCandidate := duplicateImportCandidate(t, pool, otherUser, 1, "待识别", "capture")
	if got := confirmDuplicateImport(t, srv, otherUser, otherCandidate, "x+1=2").Id; got != otherCandidate {
		t.Fatalf("another user's mistake blocked import: %s", got)
	}
}
