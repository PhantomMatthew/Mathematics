package server_test

// 冒烟测试：tombstone 复活（SMOKE_DATABASE_URL 启用，默认跳过）。
// 修复前：UpdateMistakeByPush 不摘 deleted_at，A 删 B 改（客户端更新更新）裁决 Apply
// 后实体仍不可见；create 撞既有 tombstone 直接 PK 冲突报 INTERNAL。
// 修复后：update 复活（deleted_at=NULL 摘除墓碑）；create 撞 tombstone 转 update 语义。

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/protobuf/types/known/timestamppb"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func pushMutation(t *testing.T, srv *server.MistakeServer, sctx context.Context, id uuid.UUID, op string, payload map[string]any, clientTime time.Time) *mistakev1.MutationResult {
	t.Helper()
	var raw json.RawMessage
	if payload != nil {
		raw, _ = json.Marshal(payload)
	}
	resp, err := srv.SyncPush(sctx, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: id.String(),
		Op: op, Payload: raw, ClientUpdatedAt: timestamppb.New(clientTime),
	}}})
	if err != nil {
		t.Fatalf("SyncPush %s: %v", op, err)
	}
	return resp.Results[0]
}

func TestTombstoneReviveSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)
	ctx := context.Background()

	mistakeID := uuid.New()
	content := json.RawMessage(`{"stem_text":"复活题","answer":"42"}`)
	base := time.Now()

	// 1. 设备 A 创建
	r := pushMutation(t, srv, sctx, mistakeID, "create", map[string]any{
		"subject_id": 1, "content": content, "kp_ids": []int64{}, "tag_ids": []string{},
	}, base)
	if r.Status != "applied" {
		t.Fatalf("create status = %s (%s)", r.Status, r.Message)
	}

	// 2. 设备 A 删除 → 详情不可见
	r = pushMutation(t, srv, sctx, mistakeID, "delete", nil, base.Add(time.Second))
	if r.Status != "applied" {
		t.Fatalf("delete status = %s (%s)", r.Status, r.Message)
	}
	if _, err := srv.GetMistake(sctx, &mistakev1.GetMistakeRequest{Id: mistakeID.String()}); err == nil {
		t.Fatal("删除后 GetMistake 应 NotFound")
	}

	// 3. 设备 B（本地副本更旧但 client_updated_at 更新）改 → 复活可见
	r = pushMutation(t, srv, sctx, mistakeID, "update", map[string]any{
		"subject_id": 1, "content": content, "kp_ids": []int64{}, "tag_ids": []string{},
	}, base.Add(2*time.Second))
	if r.Status != "applied" {
		t.Fatalf("update on tombstone status = %s (%s)", r.Status, r.Message)
	}
	m, err := srv.GetMistake(sctx, &mistakev1.GetMistakeRequest{Id: mistakeID.String()})
	if err != nil {
		t.Fatalf("复活后 GetMistake 应可见: %v", err)
	}
	if m.Content.GetStemText() != "复活题" {
		t.Fatalf("复活内容不符: %s", m.Content.GetStemText())
	}

	// 4. 再次删除后 create 撞 tombstone（客户端时间更新）→ 转 update 语义复活，不报 INTERNAL
	r = pushMutation(t, srv, sctx, mistakeID, "delete", nil, base.Add(3*time.Second))
	if r.Status != "applied" {
		t.Fatalf("re-delete status = %s (%s)", r.Status, r.Message)
	}
	r = pushMutation(t, srv, sctx, mistakeID, "create", map[string]any{
		"subject_id": 1, "content": content, "kp_ids": []int64{}, "tag_ids": []string{},
	}, base.Add(4*time.Second))
	if r.Status != "applied" {
		t.Fatalf("create on tombstone 应 applied（转 update 语义）, got %s (%s)", r.Status, r.Message)
	}
	if _, err := srv.GetMistake(sctx, &mistakev1.GetMistakeRequest{Id: mistakeID.String()}); err != nil {
		t.Fatalf("create 复活后 GetMistake 应可见: %v", err)
	}
	// 复活走 update 语义：不重发 mistake.created（否则 OCR 会重复识别）
	var createdEvents int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_type = 'mistake.created'
		 AND payload->>'mistake_id' = $1`, mistakeID.String()).Scan(&createdEvents); err != nil {
		t.Fatalf("count created events: %v", err)
	}
	if createdEvents != 1 {
		t.Fatalf("mistake.created 应恰好 1 条（首次创建），实际 %d", createdEvents)
	}
}
