package server_test

// 契约测试：user_data 下行 payload 与冲突 server_version 的 JSON 编码（SYNC_PROTOCOL.md §3.3，C4 回归）。
// 时间字段必须是 RFC3339 字符串、枚举必须是名字字符串（protojson 默认行为）；
// 直接 encoding/json.Marshal proto 结构体输出 {"seconds":…} / 数字枚举，iOS/Android 无法解析。

import (
	"context"
	"encoding/json"
	"os"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

// assertRFC3339 断言 m[key] 为可解析的 RFC3339 时间字符串。
func assertRFC3339(t *testing.T, m map[string]any, key string) {
	t.Helper()
	v, ok := m[key]
	if !ok {
		t.Fatalf("payload 缺字段 %s: %v", key, m)
	}
	s, ok := v.(string)
	if !ok {
		t.Fatalf("%s 应为 RFC3339 字符串, got %T (%v)", key, v, v)
	}
	if _, err := time.Parse(time.RFC3339Nano, s); err != nil {
		t.Fatalf("%s = %q 非 RFC3339: %v", key, s, err)
	}
}

// assertString 断言 m[key] 为字符串（枚举名），可附加期望值。
func assertString(t *testing.T, m map[string]any, key string, want ...string) {
	t.Helper()
	v, ok := m[key]
	if !ok {
		t.Fatalf("payload 缺字段 %s: %v", key, m)
	}
	s, ok := v.(string)
	if !ok {
		t.Fatalf("%s 应为枚举名字符串, got %T (%v)", key, v, v)
	}
	if len(want) > 0 && s != want[0] {
		t.Fatalf("%s = %q, want %q", key, s, want[0])
	}
}

func TestSyncPayloadContractSmoke(t *testing.T) {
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
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "7"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}

	srv := server.NewMistakeServer(pool)
	sctx := smokeCtx(uid)

	// 1. 创建 mistake + tag
	mistakeID := uuid.New()
	now := time.Now()
	resp, err := srv.SyncPush(sctx, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{
		{
			MutationId: uuid.New().String(), EntityType: "mistake", EntityId: mistakeID.String(),
			Op: "create", ClientUpdatedAt: timestamppb.New(now),
			Payload: json.RawMessage(`{"subject_id":1,"content":{"stem_text":"契约"},"kp_ids":[],"tag_ids":[]}`),
		},
	}})
	if err != nil {
		t.Fatalf("SyncPush create: %v", err)
	}
	if resp.Results[0].Status != "applied" {
		t.Fatalf("create status = %s (%s)", resp.Results[0].Status, resp.Results[0].Message)
	}
	tagID := uuid.New()
	tagResp, err := srv.SyncPush(sctx, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{
		{
			MutationId: uuid.New().String(), EntityType: "tag", EntityId: tagID.String(),
			Op: "create", ClientUpdatedAt: timestamppb.New(now),
			Payload: json.RawMessage(`{"name":"计算失误","type":"CAUSE","sort_order":1}`),
		},
	}})
	if err != nil {
		t.Fatalf("SyncPush create tag: %v", err)
	}
	if tagResp.Results[0].Status != "applied" {
		t.Fatalf("create tag status = %s (%s)", tagResp.Results[0].Status, tagResp.Results[0].Message)
	}

	// 2. 冲突 server_version：旧时间戳更新 → conflict，解码 ServerVersion 断言编码契约
	conflict, err := srv.SyncPush(sctx, &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{
		{
			MutationId: uuid.New().String(), EntityType: "mistake", EntityId: mistakeID.String(),
			Op: "update", ClientUpdatedAt: timestamppb.New(now.Add(-time.Hour)),
			Payload: json.RawMessage(`{"subject_id":1,"content":{"stem_text":"旧版本"},"kp_ids":[],"tag_ids":[]}`),
		},
	}})
	if err != nil {
		t.Fatalf("SyncPush stale update: %v", err)
	}
	if conflict.Results[0].Status != "conflict" {
		t.Fatalf("stale update status = %s, want conflict", conflict.Results[0].Status)
	}
	var serverVersion map[string]any
	if err := json.Unmarshal(conflict.Results[0].ServerVersion, &serverVersion); err != nil {
		t.Fatalf("server_version 不是合法 JSON: %v", err)
	}
	assertRFC3339(t, serverVersion, "created_at")
	assertRFC3339(t, serverVersion, "updated_at")
	assertString(t, serverVersion, "mastery", "UNMASTERED")
	assertString(t, serverVersion, "ocr_status")

	// 3. SyncPull 下行 payload：mistake / tag 均满足编码契约
	pull, err := srv.SyncPull(sctx, &mistakev1.SyncPullRequest{Cursor: 0, Limit: 500})
	if err != nil {
		t.Fatalf("SyncPull: %v", err)
	}
	var mistakePayload, tagPayload map[string]any
	for _, ch := range pull.Changes {
		if ch.Op != "upsert" {
			continue
		}
		var m map[string]any
		if err := json.Unmarshal(ch.Payload, &m); err != nil {
			t.Fatalf("%s payload 不是合法 JSON: %v", ch.EntityType, err)
		}
		switch ch.EntityType {
		case "mistake":
			mistakePayload = m
		case "tag":
			tagPayload = m
		}
	}
	if mistakePayload == nil || tagPayload == nil {
		t.Fatalf("应拉到 mistake 与 tag, got mistake=%v tag=%v", mistakePayload != nil, tagPayload != nil)
	}
	assertRFC3339(t, mistakePayload, "created_at")
	assertRFC3339(t, mistakePayload, "updated_at")
	assertString(t, mistakePayload, "mastery", "UNMASTERED")
	assertString(t, mistakePayload, "ocr_status")
	assertRFC3339(t, tagPayload, "created_at")
	assertRFC3339(t, tagPayload, "updated_at")
	assertString(t, tagPayload, "type", "CAUSE")
}
