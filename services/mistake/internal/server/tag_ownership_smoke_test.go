package server_test

// 冒烟测试：SyncPush 错题 tag_ids 归属校验（SMOKE_DATABASE_URL 启用，默认跳过）。
// 钉死修复前漏洞：ReplaceMistakeTags 不校验归属，可给他人私有标签挂题
// （读侧 ListMistakeTags 泄标签名、污染对方使用统计）。

import (
	"context"
	"testing"

	"github.com/google/uuid"
	"google.golang.org/protobuf/types/known/timestamppb"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func TestMistakeTagOwnershipSmoke(t *testing.T) {
	pool := smokePool(t)
	ctx := context.Background()
	srv := server.NewMistakeServer(pool)

	uidA := smokeUser(t, pool) // 标签属主
	uidB := smokeUser(t, pool) // 攻击者
	ctxA, ctxB := smokeCtx(uidA), smokeCtx(uidB)

	pushAs := func(sctx context.Context, m *mistakev1.Mutation) *mistakev1.MutationResult {
		t.Helper()
		resp, err := srv.SyncPush(sctx, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{m}})
		if err != nil {
			t.Fatalf("SyncPush: %v", err)
		}
		return resp.Results[0]
	}

	// A 的私有标签 + 一个系统预置标签
	tagA := uuid.New()
	if got := pushAs(ctxA, &mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "tag", EntityId: tagA.String(),
		Op: "create", ClientUpdatedAt: timestamppb.Now(),
		Payload: []byte(`{"name":"A的私密标签","type":"CAUSE"}`),
	}).Status; got != "applied" {
		t.Fatalf("A 建标签 status = %s", got)
	}
	sysTag := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO tags (id, user_id, name, type) VALUES ($1, NULL, '系统标签', 'CAUSE')`, sysTag); err != nil {
		t.Fatalf("insert system tag: %v", err)
	}

	mkMistake := func(tagIDs []string) *mistakev1.Mutation {
		ids := ""
		for i, id := range tagIDs {
			if i > 0 {
				ids += ","
			}
			ids += `"` + id + `"`
		}
		return &mistakev1.Mutation{
			MutationId: uuid.New().String(), EntityType: "mistake", EntityId: uuid.New().String(),
			Op: "create", ClientUpdatedAt: timestamppb.Now(),
			Payload: []byte(`{"subject_id":1,"content":{"stem_text":"题"},"tag_ids":[` + ids + `]}`),
		}
	}

	// B 挂 A 的私有标签 → VALIDATION_FAILED，且错题不得落库
	m1 := mkMistake([]string{tagA.String()})
	r := pushAs(ctxB, m1)
	if r.Status != "error" || r.Code != "VALIDATION_FAILED" {
		t.Fatalf("跨用户挂标签应 VALIDATION_FAILED, got %+v", r)
	}
	var n int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM mistakes WHERE id = $1`,
		uuid.MustParse(m1.EntityId)).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 0 {
		t.Fatal("归属校验失败的错题不应落库")
	}

	// B 挂不存在的标签 → VALIDATION_FAILED
	if r := pushAs(ctxB, mkMistake([]string{uuid.NewString()})); r.Code != "VALIDATION_FAILED" {
		t.Fatalf("不存在标签应 VALIDATION_FAILED, got %+v", r)
	}

	// B 挂系统预置标签 → 放行
	if r := pushAs(ctxB, mkMistake([]string{sysTag.String()})); r.Status != "applied" {
		t.Fatalf("系统预置标签应可挂, got %+v", r)
	}

	// A 挂自己的标签 → 放行（回归不误伤）
	if r := pushAs(ctxA, mkMistake([]string{tagA.String()})); r.Status != "applied" {
		t.Fatalf("自有标签应可挂, got %+v", r)
	}
}
