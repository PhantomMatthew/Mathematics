package server_test

// 冒烟测试：需要真实 Postgres（docker run postgres:16-alpine），
// 通过 SMOKE_DATABASE_URL 环境变量启用，默认跳过。

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/phantommatthew/mathematics/pkg/auth"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func smokeCtx(uid uuid.UUID) context.Context {
	return auth.ContextWithClaims(context.Background(), &auth.Claims{UserID: uid})
}

func TestSyncPushPullSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	// 准备用户（FK 约束）
	uid := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "1"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	// 学科种子
	if _, err := pool.Exec(ctx,
		`INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatalf("insert subject: %v", err)
	}

	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)

	mistakeID := uuid.New()
	content := json.RawMessage(`{"stem_text":"求解 x^2-5x+6=0","answer":"x=2 或 x=3"}`)
	payload, _ := json.Marshal(map[string]any{
		"subject_id": 1, "content": content, "source": "期中试卷", "kp_ids": []int64{}, "tag_ids": []string{},
	})

	push := func(mutations ...*mistakev1.Mutation) *mistakev1.SyncPushResponse {
		resp, err := srv.SyncPush(sctx, &mistakev1.SyncPushRequest{Mutations: mutations})
		if err != nil {
			t.Fatalf("SyncPush: %v", err)
		}
		return resp
	}

	// 1. 创建
	now := time.Now()
	resp := push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: mistakeID.String(),
		Op: "create", ClientUpdatedAt: timestamppb.New(now), Payload: payload,
	})
	if got := resp.Results[0].Status; got != "applied" {
		t.Fatalf("create status = %s (%s)", got, resp.Results[0].Message)
	}

	// 2. 幂等重放同一 mutation_id → duplicate
	dupID := uuid.New().String()
	p1 := push(&mistakev1.Mutation{
		MutationId: dupID, EntityType: "mistake", EntityId: uuid.New().String(),
		Op: "create", ClientUpdatedAt: timestamppb.New(now),
		Payload: json.RawMessage(`{"subject_id":1,"content":{"stem_text":"幂等探针"}}`),
	})
	p2 := push(&mistakev1.Mutation{
		MutationId: dupID, EntityType: "mistake", EntityId: uuid.New().String(),
		Op: "create", ClientUpdatedAt: timestamppb.New(now),
		Payload: json.RawMessage(`{"subject_id":1,"content":{"stem_text":"幂等探针"}}`),
	})
	if p1.Results[0].Status != "applied" || p2.Results[0].Status != "duplicate" {
		t.Fatalf("idempotency: p1=%s p2=%s", p1.Results[0].Status, p2.Results[0].Status)
	}

	// 3. 旧时间戳更新 → conflict（服务端版本胜出）
	conflict := push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: mistakeID.String(),
		Op: "update", ClientUpdatedAt: timestamppb.New(now.Add(-time.Hour)),
		Payload: payload,
	})
	if got := conflict.Results[0].Status; got != "conflict" {
		t.Fatalf("stale update status = %s, want conflict", got)
	}
	if len(conflict.Results[0].ServerVersion) == 0 {
		t.Fatal("conflict 未携带 server_version")
	}

	// 4. 新时间戳更新 → applied
	newer := push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: mistakeID.String(),
		Op: "update", ClientUpdatedAt: timestamppb.New(now.Add(time.Minute)),
		Payload: json.RawMessage(`{"subject_id":1,"content":{"stem_text":"求解 x^2-5x+6=0（订正）","answer":"x=2 或 x=3"},"kp_ids":[],"tag_ids":[]}`),
	})
	if got := newer.Results[0].Status; got != "applied" {
		t.Fatalf("update status = %s (%s)", got, newer.Results[0].Message)
	}

	// 5. 删除
	del := push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: mistakeID.String(),
		Op: "delete", ClientUpdatedAt: timestamppb.New(now.Add(2 * time.Minute)),
	})
	if got := del.Results[0].Status; got != "applied" {
		t.Fatalf("delete status = %s", got)
	}

	// 6. 全量 pull：按 §5.2「窗口内同一实体只下发最新一次」——
	// mistakeID 最终状态是被删除 → 应只出现一条 delete；
	// 另建一个只创建+更新的实体 → 应只出现一条 upsert 且为最新内容
	keepID := uuid.New()
	push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: keepID.String(),
		Op: "create", ClientUpdatedAt: timestamppb.New(now.Add(3 * time.Minute)),
		Payload: json.RawMessage(`{"subject_id":1,"content":{"stem_text":"保留实体 v1"},"kp_ids":[],"tag_ids":[]}`),
	})
	push(&mistakev1.Mutation{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: keepID.String(),
		Op: "update", ClientUpdatedAt: timestamppb.New(now.Add(4 * time.Minute)),
		Payload: json.RawMessage(`{"subject_id":1,"content":{"stem_text":"保留实体 v2"},"kp_ids":[],"tag_ids":[]}`),
	})

	pull, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: 0, Limit: 500})
	if err != nil {
		t.Fatalf("SyncPull: %v", err)
	}
	var lastSeq int64
	entityOps := map[string][]string{}
	entityPayload := map[string][]byte{}
	for _, ch := range pull.Changes {
		if ch.SyncSeq < lastSeq {
			t.Fatal("changes 未按 sync_seq 升序")
		}
		lastSeq = ch.SyncSeq
		entityOps[ch.EntityId] = append(entityOps[ch.EntityId], ch.Op)
		entityPayload[ch.EntityId] = ch.Payload
	}

	if ops := entityOps[mistakeID.String()]; len(ops) != 1 || ops[0] != "delete" {
		t.Fatalf("已删实体应只有一条 delete, got %v", ops)
	}
	if ops := entityOps[keepID.String()]; len(ops) != 1 || ops[0] != "upsert" {
		t.Fatalf("保留实体应只有一条 upsert, got %v", ops)
	}
	if !json.Valid(entityPayload[keepID.String()]) ||
		!strings.Contains(string(entityPayload[keepID.String()]), "保留实体 v2") {
		t.Fatal("upsert payload 不是最新版本")
	}
	if pull.NextCursor <= 0 {
		t.Fatal("next_cursor 未前进")
	}

	// 7. 增量 pull（游标 = next_cursor）应为空
	pull2, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: pull.NextCursor, Limit: 500})
	if err != nil {
		t.Fatalf("SyncPull incremental: %v", err)
	}
	if len(pull2.Changes) != 0 || pull2.HasMore {
		t.Fatalf("增量 pull 应为空, got %d changes", len(pull2.Changes))
	}
}

func TestListMistakesFilteredSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "3"+uid.String()[:10]); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学'), (2, '物理') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	// 知识点 + 标签
	var kpID int64
	if err := pool.QueryRow(ctx, `INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, '过滤测试知识点', 3) RETURNING id`).Scan(&kpID); err != nil {
		t.Fatal(err)
	}
	tagID := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO tags (id, user_id, name, type) VALUES ($1, $2, '计算失误', 'CAUSE')`, tagID, uid); err != nil {
		t.Fatal(err)
	}

	// 造 5 道错题：3 道数学（2 道挂 kp+tag，1 道含「函数」关键词），2 道物理
	mk := func(subject int16, stem string, withKp bool, mastery string) uuid.UUID {
		id := uuid.New()
		if _, err := pool.Exec(ctx,
			`INSERT INTO mistakes (id, user_id, subject_id, content, mastery) VALUES ($1,$2,$3,$4,$5)`,
			id, uid, subject, `{"stem_text":"`+stem+`"}`, mastery); err != nil {
			t.Fatal(err)
		}
		if withKp {
			if _, err := pool.Exec(ctx, `INSERT INTO mistake_kps (mistake_id, kp_id, confirmed) VALUES ($1,$2,true)`, id, kpID); err != nil {
				t.Fatal(err)
			}
			if _, err := pool.Exec(ctx, `INSERT INTO mistake_tags (mistake_id, tag_id) VALUES ($1,$2)`, id, tagID); err != nil {
				t.Fatal(err)
			}
		}
		return id
	}
	mk(1, "求函数 f(x) 的单调区间", true, "UNMASTERED")
	mk(1, "解一元二次方程 x²-1=0", true, "REVIEWING")
	mk(1, "计算三角函数值", false, "MASTERED")
	mk(2, "牛顿第二定律应用", false, "UNMASTERED")
	mk(2, "电路分析基础", false, "UNMASTERED")
	time.Sleep(10 * time.Millisecond) // 保证 created_at 有序

	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)

	list := func(req *mistakev1.ListMistakesRequest) *mistakev1.ListMistakesResponse {
		resp, err := srv.ListMistakes(sctx, req)
		if err != nil {
			t.Fatalf("ListMistakes: %v", err)
		}
		return resp
	}
	// 学科过滤（Page 为 nil 时走默认 limit，proto 可选字段安全）
	if n := len(list(&mistakev1.ListMistakesRequest{SubjectId: 2}).Items); n != 2 {
		t.Errorf("学科过滤应 2 条, got %d", n)
	}
	// 知识点过滤
	if n := len(list(&mistakev1.ListMistakesRequest{KpId: kpID}).Items); n != 2 {
		t.Errorf("kp 过滤应 2 条, got %d", n)
	}
	// 标签过滤
	if n := len(list(&mistakev1.ListMistakesRequest{TagId: tagID.String()}).Items); n != 2 {
		t.Errorf("tag 过滤应 2 条, got %d", n)
	}
	// mastery 过滤
	if n := len(list(&mistakev1.ListMistakesRequest{Mastery: commonv1.MasteryStatus_UNMASTERED}).Items); n != 3 {
		t.Errorf("mastery 过滤应 3 条, got %d", n)
	}
	// 全文检索（simple 配置按字/词匹配）
	if n := len(list(&mistakev1.ListMistakesRequest{Q: "牛顿"}).Items); n != 1 {
		t.Errorf("全文检索「牛顿」应 1 条, got %d", n)
	}
	// 组合过滤：数学 + UNMASTERED
	if n := len(list(&mistakev1.ListMistakesRequest{SubjectId: 1, Mastery: commonv1.MasteryStatus_UNMASTERED}).Items); n != 1 {
		t.Errorf("组合过滤应 1 条, got %d", n)
	}
	// keyset 分页：limit=2 循环拉完 5 条，无重无漏
	seen := map[string]bool{}
	cursor := ""
	for page := 0; ; page++ {
		resp := list(&mistakev1.ListMistakesRequest{
			Page: &commonv1.PageRequest{Cursor: cursor, Limit: 2},
		})
		for _, it := range resp.Items {
			if seen[it.Id] {
				t.Fatalf("分页出现重复: %s", it.Id)
			}
			seen[it.Id] = true
		}
		if !resp.Page.HasMore {
			break
		}
		cursor = resp.Page.NextCursor
		if page > 10 {
			t.Fatal("分页未收敛")
		}
	}
	if len(seen) != 5 {
		t.Fatalf("分页拉取总数 = %d, want 5", len(seen))
	}
}
