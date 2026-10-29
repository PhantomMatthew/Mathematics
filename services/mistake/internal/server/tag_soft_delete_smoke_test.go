package server_test

// 冒烟测试：tags 软删（000013，SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：DeleteTag 由硬删改软删后——删除以 op="delete" 事件进入 pull 序列
// （多设备可见）、系统预置标签拒删、查询/列表过滤已删标签、
// mistake_tags 关联不级联清理（读侧过滤）、tombstone 可经 LWW 复活。

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/protobuf/types/known/timestamppb"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func TestTagSoftDeleteSyncSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	ctx := context.Background()
	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)

	push := func(m *mistakev1.Mutation) *mistakev1.MutationResult {
		resp, err := srv.SyncPush(sctx, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{m}})
		if err != nil {
			t.Fatalf("SyncPush: %v", err)
		}
		return resp.Results[0]
	}
	// 另一台设备视角：从 cursor 0 全量 pull
	pullOps := func(entityID string) (ops []string, payloads [][]byte) {
		pull, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: 0, Limit: 500})
		if err != nil {
			t.Fatalf("SyncPull: %v", err)
		}
		for _, ch := range pull.Changes {
			if ch.EntityId == entityID {
				ops = append(ops, ch.Op)
				payloads = append(payloads, ch.Payload)
			}
		}
		return ops, payloads
	}

	// 创建标签 + 一道挂该标签的错题
	tagID := uuid.New()
	if got := push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "tag", EntityId: tagID.String(),
		Op: "create", ClientUpdatedAt: timestamppb.Now(),
		Payload: []byte(`{"name":"计算失误","type":"CAUSE","sort_order":1}`),
	}).Status; got != "applied" {
		t.Fatalf("create tag status = %s", got)
	}
	mistakeID := uuid.New()
	if got := push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: mistakeID.String(),
		Op: "create", ClientUpdatedAt: timestamppb.Now(),
		Payload: []byte(`{"subject_id":1,"content":{"stem_text":"挂标签的题"},"tag_ids":["` + tagID.String() + `"]}`),
	}).Status; got != "applied" {
		t.Fatalf("create mistake status = %s", got)
	}

	// 删除 → 软删而非物理删除
	time.Sleep(10 * time.Millisecond) // 保证 client_updated_at 晚于服务端 updated_at
	if got := push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "tag", EntityId: tagID.String(),
		Op: "delete", ClientUpdatedAt: timestamppb.Now(),
	}).Status; got != "applied" {
		t.Fatalf("delete tag status = %s", got)
	}
	var deleted bool
	if err := pool.QueryRow(ctx,
		`SELECT deleted_at IS NOT NULL FROM tags WHERE id = $1`, tagID).Scan(&deleted); err != nil {
		t.Fatalf("reload tag: %v", err)
	}
	if !deleted {
		t.Fatal("删除后 deleted_at 应已置位（软删，行仍在）")
	}

	// 其他设备 pull：该标签只出现一次，op="delete"，无 payload
	ops, payloads := pullOps(tagID.String())
	if len(ops) != 1 || ops[0] != "delete" {
		t.Fatalf("下行应只有一条 delete 事件, got %v", ops)
	}
	if len(payloads[0]) != 0 {
		t.Fatalf("delete 事件不应携带 payload, got %s", payloads[0])
	}

	// 标签筛选查询不再命中已删标签
	list, err := srv.ListMistakes(sctx, &mistakev1.ListMistakesRequest{TagId: tagID.String()})
	if err != nil {
		t.Fatalf("ListMistakes: %v", err)
	}
	if len(list.Items) != 0 {
		t.Fatalf("按已删标签筛选应 0 条, got %d", len(list.Items))
	}

	// mistake 下行 payload 不再引用已删标签（读侧 join 过滤）
	_, mPayloads := pullOps(mistakeID.String())
	if len(mPayloads) != 1 || strings.Contains(string(mPayloads[0]), tagID.String()) {
		t.Fatalf("mistake payload 不应包含已删标签: %s", mPayloads)
	}

	// mistake_tags 关联行不级联清理（与 mistakes 软删语义一致：读侧过滤而非级联）
	var links int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM mistake_tags WHERE mistake_id = $1 AND tag_id = $2`, mistakeID, tagID).Scan(&links); err != nil {
		t.Fatalf("count mistake_tags: %v", err)
	}
	if links != 1 {
		t.Fatalf("标签软删不应联动清理 mistake_tags, got %d", links)
	}

	// 重复删除幂等（tombstone 上再删 = noop applied）
	time.Sleep(10 * time.Millisecond)
	if got := push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "tag", EntityId: tagID.String(),
		Op: "delete", ClientUpdatedAt: timestamppb.Now(),
	}).Status; got != "applied" {
		t.Fatalf("重复删除应幂等 applied, got %s", got)
	}

	// LWW 复活：客户端带来更新的 update → tombstone 复活，下行重新出现 upsert
	time.Sleep(10 * time.Millisecond)
	if got := push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "tag", EntityId: tagID.String(),
		Op: "update", ClientUpdatedAt: timestamppb.Now(),
		Payload: []byte(`{"name":"计算失误（复活）","type":"CAUSE","sort_order":2}`),
	}).Status; got != "applied" {
		t.Fatalf("复活 update status = %s", got)
	}
	var name string
	if err := pool.QueryRow(ctx,
		`SELECT name FROM tags WHERE id = $1 AND deleted_at IS NULL`, tagID).Scan(&name); err != nil {
		t.Fatalf("复活后标签应可读: %v", err)
	}
	if name != "计算失误（复活）" {
		t.Fatalf("复活后 name = %q", name)
	}
	ops, _ = pullOps(tagID.String())
	if len(ops) != 1 || ops[0] != "upsert" {
		t.Fatalf("复活后下行应为一条 upsert, got %v", ops)
	}
}

func TestSystemTagReadOnlySmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	ctx := context.Background()
	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)

	// 系统预置标签（user_id IS NULL）
	sysTagID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO tags (id, user_id, name, type) VALUES ($1, NULL, '系统预置标签', 'CAUSE')`, sysTagID); err != nil {
		t.Fatalf("insert system tag: %v", err)
	}

	push := func(op string) *mistakev1.MutationResult {
		resp, err := srv.SyncPush(sctx, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{{
			MutationId: uuid.New().String(), EntityType: "tag", EntityId: sysTagID.String(),
			Op: op, ClientUpdatedAt: timestamppb.Now(),
			Payload: []byte(`{"name":"篡改","type":"CAUSE"}`),
		}}})
		if err != nil {
			t.Fatalf("SyncPush: %v", err)
		}
		return resp.Results[0]
	}

	// 拒删 / 拒改：显式 error，不是静默 noop
	if r := push("delete"); r.Status != "error" {
		t.Fatalf("删除系统预置标签应被拒, got %s", r.Status)
	}
	if r := push("update"); r.Status != "error" {
		t.Fatalf("更新系统预置标签应被拒, got %s", r.Status)
	}
	var alive bool
	if err := pool.QueryRow(ctx,
		`SELECT deleted_at IS NULL FROM tags WHERE id = $1`, sysTagID).Scan(&alive); err != nil {
		t.Fatalf("reload system tag: %v", err)
	}
	if !alive {
		t.Fatal("系统预置标签不应被删除")
	}

	// 预置标签照常下行（upsert）
	pull, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: 0, Limit: 500})
	if err != nil {
		t.Fatalf("SyncPull: %v", err)
	}
	found := false
	for _, ch := range pull.Changes {
		if ch.EntityId == sysTagID.String() {
			found = true
			if ch.Op != "upsert" {
				t.Fatalf("预置标签下行应为 upsert, got %s", ch.Op)
			}
		}
	}
	if !found {
		t.Fatal("预置标签应出现在下行序列")
	}
}
