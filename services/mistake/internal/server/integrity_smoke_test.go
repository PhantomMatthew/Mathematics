package server_test

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func TestOfflinePushAndRetentionSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	srv := server.NewMistakeServer(pool)
	id := uuid.New().String()
	push := func(op string, base int64) *mistakev1.MutationResult {
		t.Helper()
		resp, err := srv.SyncPush(smokeCtx(uid), &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{{
			MutationId: uuid.New().String(), EntityType: "mistake", EntityId: id,
			Op: op, BaseSeq: base, ClientUpdatedAt: timestamppb.New(time.Now().Add(-24 * time.Hour)),
			Payload: []byte(`{"subject_id":1,"content":{"stem_text":"offline"}}`),
		}}})
		if err != nil {
			t.Fatal(err)
		}
		result := resp.Results[0]
		if result.Status != "applied" {
			t.Fatalf("%s: %s (%s)", op, result.Status, result.Message)
		}
		return result
	}
	created := push("create", 0)
	updated := push("update", created.SyncSeq)
	pull, err := srv.SyncPull(smokeCtx(uid), &mistakev1.SyncPullRequest{Cursor: created.SyncSeq})
	if err != nil {
		t.Fatalf("ordinary updates must not expire a cursor: %v", err)
	}
	if len(pull.Changes) == 0 || pull.NextCursor < updated.SyncSeq {
		t.Fatal("updated entity missing from incremental pull")
	}
	push("delete", updated.SyncSeq)
	fetchOutbox(t, pool, eventbus.TopicMistakeConfirmed, id)
}

func TestConflictReplayIncludesFullVersionSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	ctx := context.Background()
	id, tag := uuid.New(), uuid.New()
	var kp int64
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points(subject_id,name,level) VALUES (1,'conflict',3) RETURNING id`).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO tags(id,user_id,name,type) VALUES ($1,$2,'server-tag','CUSTOM')`, tag, uid); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO mistakes(id,user_id,subject_id,content) VALUES ($1,$2,1,'{"stem_text":"server"}')`, id, uid); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO mistake_kps(mistake_id,kp_id,confirmed) VALUES ($1,$2,true)`, id, kp); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO mistake_tags(mistake_id,tag_id) VALUES ($1,$2)`, id, tag); err != nil {
		t.Fatal(err)
	}
	srv := server.NewMistakeServer(pool)
	for _, entity := range []struct{ kind, id string }{{"mistake", id.String()}, {"tag", tag.String()}} {
		t.Run(entity.kind, func(t *testing.T) {
			mutation := &mistakev1.Mutation{
				MutationId: uuid.New().String(), EntityType: entity.kind, EntityId: entity.id,
				Op: "update", ClientUpdatedAt: timestamppb.New(time.Now().Add(-time.Hour)),
				Payload: []byte(`{"subject_id":1,"name":"local","content":{"stem_text":"local"}}`),
			}
			var first []byte
			for i := 0; i < 2; i++ {
				resp, err := srv.SyncPush(smokeCtx(uid), &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{mutation}})
				if err != nil {
					t.Fatal(err)
				}
				result := resp.Results[0]
				if result.Status != "conflict" || len(result.ServerVersion) == 0 {
					t.Fatalf("attempt %d: %s, server=%s", i, result.Status, result.ServerVersion)
				}
				if i == 0 {
					first = result.ServerVersion
				} else if string(first) != string(result.ServerVersion) {
					t.Fatal("conflict replay changed its adjudicated version")
				}
			}
			if entity.kind == "mistake" {
				var version mistakev1.Mistake
				if err := protojson.Unmarshal(first, &version); err != nil {
					t.Fatal(err)
				}
				if len(version.KpIds) != 1 || version.KpIds[0] != kp || len(version.TagIds) != 1 || version.TagIds[0] != tag.String() {
					t.Fatalf("conflict omitted associations: %s", first)
				}
			} else {
				var version map[string]any
				if err := json.Unmarshal(first, &version); err != nil {
					t.Fatal(err)
				}
				if version["name"] != "server-tag" || version["type"] != "CUSTOM" {
					t.Fatalf("incomplete tag: %s", first)
				}
			}
		})
	}
}

func TestLateRecognitionCannotOverwriteHumanContentSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	ctx := context.Background()
	srv := server.NewMistakeServer(pool)
	var kp int64
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points(subject_id,name,level) VALUES (1,'ocr-suggestion',3) RETURNING id`).Scan(&kp); err != nil {
		t.Fatal(err)
	}
	for _, recognizeFirst := range []bool{true, false} {
		id := uuid.New()
		if _, err := pool.Exec(ctx, `INSERT INTO mistakes(id,user_id,subject_id,content) VALUES ($1,$2,1,'{"images":["original","second"]}')`, id, uid); err != nil {
			t.Fatal(err)
		}
		request := &mistakev1.ApplyOcrResultRequest{
			MistakeId: id.String(), Recognized: &commonv1.ProblemContent{StemText: "recognized", Images: []string{"original"}},
			ResultId:       uuid.New().String(),
			SuggestedKpIds: []int64{kp},
		}
		if recognizeFirst {
			first, err := srv.ApplyOcrResult(smokeCtx(uid), request)
			if err != nil {
				t.Fatal(err)
			}
			if len(first.Content.Images) != 2 {
				t.Fatal("recognition discarded an original image")
			}
			replay, err := srv.ApplyOcrResult(smokeCtx(uid), request)
			if err != nil || replay.SyncSeq != first.SyncSeq {
				t.Fatalf("replayed recognition was applied again: %v", err)
			}
		}
		humanStem := "human-after-recognition"
		if !recognizeFirst {
			humanStem = "human-before-recognition"
		}
		if _, err := srv.ConfirmOcr(smokeCtx(uid), &mistakev1.ConfirmOcrRequest{
			Id: id.String(), Accepted: true, Content: &commonv1.ProblemContent{StemText: humanStem, Images: []string{"original"}},
		}); err != nil {
			t.Fatal(err)
		}
		if _, err := srv.ApplyOcrResult(smokeCtx(uid), request); err != nil {
			t.Fatal(err)
		}
		ev, err := eventbus.NewEvent(eventbus.TopicMistakeRecognized, map[string]any{
			"mistake_id": id.String(), "recognized": map[string]any{"stem_text": "late event"},
			"suggested_kp_ids": []int64{kp},
		})
		if err != nil {
			t.Fatal(err)
		}
		if err := server.NewRecognizedConsumer(pool).Handle(ctx, ev); err != nil {
			t.Fatal(err)
		}
		var stem, image string
		if err := pool.QueryRow(ctx, `SELECT content->>'stem_text',content->'images'->>0 FROM mistakes WHERE id=$1`, id).Scan(&stem, &image); err != nil {
			t.Fatal(err)
		}
		if stem != humanStem || image != "original" {
			t.Fatalf("human content overwritten: %q, %q", stem, image)
		}
		var suggestions int
		if err := pool.QueryRow(ctx, `SELECT count(*) FROM mistake_kps WHERE mistake_id=$1 AND deleted_at IS NULL`, id).Scan(&suggestions); err != nil {
			t.Fatal(err)
		}
		if suggestions != 0 {
			t.Fatal("late recognition restored rejected knowledge points")
		}
	}
}

func TestHumanContentEditBlocksRecognitionSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	srv := server.NewMistakeServer(pool)
	for _, editContent := range []bool{false, true} {
		id := uuid.New()
		var seq int64
		if err := pool.QueryRow(context.Background(),
			`INSERT INTO mistakes(id,user_id,subject_id,content) VALUES ($1,$2,1,'{"images":["original"]}') RETURNING sync_seq`,
			id, uid).Scan(&seq); err != nil {
			t.Fatal(err)
		}
		payload := []byte(`{"subject_id":1,"content":{"images":["original"]}}`)
		expected := "recognized"
		if editContent {
			payload = []byte(`{"subject_id":1,"content":{"stem_text":"human","images":["original"]}}`)
			expected = "human"
		}
		resp, err := srv.SyncPush(smokeCtx(uid), &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{{
			MutationId: uuid.New().String(), EntityType: "mistake", EntityId: id.String(), Op: "update",
			BaseSeq: seq, ClientUpdatedAt: timestamppb.Now(), Payload: payload,
		}}})
		if err != nil || resp.Results[0].Status != "applied" {
			t.Fatalf("push: %v, %v", resp, err)
		}
		result, err := srv.ApplyOcrResult(smokeCtx(uid), &mistakev1.ApplyOcrResultRequest{
			MistakeId: id.String(), Recognized: &commonv1.ProblemContent{StemText: "recognized", Images: []string{"original"}},
		})
		if err != nil || result.Content.StemText != expected || result.OcrStatus != "DONE" {
			t.Fatalf("content edit=%v: got %v, err=%v", editContent, result, err)
		}
	}
}

func TestCrossServiceCreatePublishesConfirmationSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	id := uuid.New().String()
	srv := server.NewMistakeServer(pool)
	req := &mistakev1.CreateMistakeRequest{Id: id, SubjectId: 1, Content: &commonv1.ProblemContent{StemText: "generated"}}
	for i := 0; i < 2; i++ {
		if _, err := srv.CreateMistake(smokeCtx(uid), req); err != nil {
			t.Fatal(err)
		}
	}
	var count int
	if err := pool.QueryRow(context.Background(), `SELECT count(*) FROM outbox_events WHERE event_type=$1 AND payload->>'mistake_id'=$2`, eventbus.TopicMistakeConfirmed, id).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 1 {
		t.Fatalf("idempotent creation published %d confirmations", count)
	}
	req.Id = uuid.New().String()
	req.KpIds = []int64{1 << 62}
	if _, err := srv.CreateMistake(smokeCtx(uid), req); err == nil {
		t.Fatal("invalid association unexpectedly succeeded")
	}
	if err := pool.QueryRow(context.Background(), `SELECT count(*) FROM mistakes WHERE id=$1`, req.Id).Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatal("failed association left a partially created mistake")
	}
}
