package server_test

// 契约测试：practice_data 下行 payload JSON 编码（SYNC_PROTOCOL.md §3.3，C4 回归）。
// 时间字段必须是 RFC3339 字符串、枚举必须是名字字符串（protojson 默认行为）；
// 直接 encoding/json.Marshal proto 结构体输出 {"seconds":…} / 数字枚举，客户端无法解析。

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/phantommatthew/mathematics/pkg/auth"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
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

func TestSyncPullPayloadContractSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	itemID, problemID := setupPracticeGraph(t, ctx, pool, uid)
	attemptID := uuid.New()

	srv := server.NewPracticeServer(pool, nil) // nil mistake client：本用例不触达 mistake-svc
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	if _, err := srv.SyncPush(sctx, &practicev1.SyncPushRequest{Mutations: []*practicev1.AttemptMutation{
		{
			MutationId:  attemptID.String(),
			ItemId:      itemID.String(),
			ProblemId:   problemID.String(),
			UserAnswer:  "42",
			DurationMs:  900,
			AttemptedAt: timestamppb.New(time.Now()),
		},
	}}); err != nil {
		t.Fatalf("SyncPush: %v", err)
	}
	if _, err := pool.Exec(ctx,
		`UPDATE practice_attempts SET is_correct=true, graded_by='LLM', grading_comment='解答不可通过同步泄露' WHERE id=$1`, attemptID); err != nil {
		t.Fatal(err)
	}

	pull, err := srv.SyncPull(sctx, &practicev1.SyncPullRequest{Cursor: 0, Limit: 500})
	if err != nil {
		t.Fatalf("SyncPull: %v", err)
	}
	payloads := map[string]map[string]any{}
	for _, ch := range pull.Changes {
		var m map[string]any
		if err := json.Unmarshal(ch.Payload, &m); err != nil {
			t.Fatalf("%s payload 不是合法 JSON: %v", ch.EntityType, err)
		}
		if payloads[ch.EntityType] == nil {
			payloads[ch.EntityType] = m
		}
	}
	for _, et := range []string{"generated_problem", "practice_set", "practice_item", "practice_attempt"} {
		if payloads[et] == nil {
			t.Fatalf("缺少 %s 变更", et)
		}
	}

	// generated_problem / practice_item / practice_attempt：sqlc 行或手写 DTO（time.Time → RFC3339）
	assertRFC3339(t, payloads["generated_problem"], "created_at")
	assertString(t, payloads["generated_problem"], "status")
	assertRFC3339(t, payloads["practice_attempt"], "attempted_at")
	if _, exists := payloads["practice_attempt"]["grading_comment"]; exists {
		t.Fatal("sync payload must omit result-only grading_comment")
	}
	assertString(t, payloads["practice_attempt"], "graded_by", "LLM")

	// practice_set：proto 消息经 protojson——created_at RFC3339、source/status 枚举名
	assertRFC3339(t, payloads["practice_set"], "created_at")
	assertString(t, payloads["practice_set"], "source", "MANUAL")
	assertString(t, payloads["practice_set"], "status", "GENERATING")

	if _, err := pool.Exec(ctx,
		`UPDATE practice_sets SET status='FINISHED' WHERE id=(SELECT set_id FROM practice_items WHERE id=$1)`, itemID); err != nil {
		t.Fatal(err)
	}
	pull, err = srv.SyncPull(sctx, &practicev1.SyncPullRequest{Cursor: 0, Limit: 500})
	if err != nil {
		t.Fatal(err)
	}
	for _, change := range pull.Changes {
		if change.EntityType != "practice_attempt" {
			continue
		}
		var payload map[string]any
		if err := json.Unmarshal(change.Payload, &payload); err != nil {
			t.Fatal(err)
		}
		if _, exists := payload["grading_comment"]; exists {
			t.Fatal("finished attempt sync must also omit result-only grading_comment")
		}
	}
}
