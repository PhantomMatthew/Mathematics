package server_test

// 冒烟测试：归档 / 取消归档的 outbox 事件仅在状态真正变化时产生（批量与 sync push 两条路径）。

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/protobuf/types/known/timestamppb"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func TestArchiveEventsSmoke(t *testing.T) {
	pool := smokePool(t)
	ctx := context.Background()
	srv := server.NewMistakeServer(pool)
	uid := smokeUser(t, pool)
	c := smokeCtx(uid)

	id := uuid.New().String()
	body, _ := json.Marshal(map[string]any{"subject_id": 1, "content": map[string]any{"stem_text": "归档事件"}})
	resp, err := srv.SyncPush(c, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{
		{MutationId: uuid.New().String(), ClientUpdatedAt: timestamppb.Now(), EntityType: "mistake", EntityId: id, Op: "create", Payload: body},
	}})
	if err != nil || resp.Results[0].Status != "applied" {
		t.Fatalf("create: %v %+v", err, resp)
	}

	count := func(topic string) int {
		t.Helper()
		var n int
		if err := pool.QueryRow(ctx, `SELECT count(*) FROM outbox_events WHERE event_type=$1 AND payload->>'mistake_id'=$2`, topic, id).Scan(&n); err != nil {
			t.Fatal(err)
		}
		return n
	}
	batch := func(action string) {
		t.Helper()
		if _, err := srv.BatchMistakeAction(c, &mistakev1.BatchMistakeActionRequest{Ids: []string{id}, Action: action}); err != nil {
			t.Fatal(err)
		}
	}

	batch("archive")
	batch("archive") // 幂等：不重复发事件
	if count("mistake.archived") != 1 {
		t.Fatalf("archived 事件数 = %d, want 1", count("mistake.archived"))
	}
	batch("unarchive")
	batch("unarchive")
	if count("mistake.unarchived") != 1 {
		t.Fatalf("unarchived 事件数 = %d, want 1", count("mistake.unarchived"))
	}

	// sync push 路径
	push := func(archived bool) {
		t.Helper()
		p, _ := json.Marshal(map[string]any{"subject_id": 1, "content": map[string]any{"stem_text": "归档事件"}, "archived": archived})
		r, err := srv.SyncPush(c, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{
			{MutationId: uuid.New().String(), ClientUpdatedAt: timestamppb.Now(), EntityType: "mistake", EntityId: id, Op: "update", Payload: p},
		}})
		if err != nil || r.Results[0].Status != "applied" {
			t.Fatalf("push archived=%v: %v %+v", archived, err, r)
		}
	}
	push(true)
	if count("mistake.archived") != 2 {
		t.Fatalf("sync 归档后 archived 事件数 = %d, want 2", count("mistake.archived"))
	}
	push(false)
	if count("mistake.unarchived") != 2 {
		t.Fatalf("sync 取消归档后 unarchived 事件数 = %d, want 2", count("mistake.unarchived"))
	}
}
