package server_test

// 契约测试：review_data 下行 payload JSON 编码（SYNC_PROTOCOL.md §3.3，C4 回归）。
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

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	reviewv1 "github.com/phantommatthew/mathematics/gen/review/v1"
	"github.com/phantommatthew/mathematics/services/review/internal/server"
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
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "6"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"t"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}

	srv := server.NewReviewServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	plan, err := srv.CreatePlan(sctx, &reviewv1.CreatePlanRequest{MistakeId: mistakeID.String()})
	if err != nil {
		t.Fatalf("CreatePlan: %v", err)
	}
	if _, err := srv.SubmitReviewLog(sctx, &reviewv1.SubmitReviewLogRequest{
		Id: uuid.New().String(), PlanId: plan.Id, MistakeId: mistakeID.String(),
		Grade:      commonv1.ReviewGrade_FUZZY,
		DurationMs: 1200,
		ReviewedAt: timestamppb.Now(),
	}); err != nil {
		t.Fatalf("SubmitReviewLog: %v", err)
	}

	pull, err := srv.SyncPull(sctx, &reviewv1.SyncPullRequest{Cursor: 0, Limit: 500})
	if err != nil {
		t.Fatalf("SyncPull: %v", err)
	}
	var planPayload, logPayload map[string]any
	for _, ch := range pull.Changes {
		var m map[string]any
		if err := json.Unmarshal(ch.Payload, &m); err != nil {
			t.Fatalf("%s payload 不是合法 JSON: %v", ch.EntityType, err)
		}
		switch ch.EntityType {
		case "review_plan":
			planPayload = m
		case "review_log":
			logPayload = m
		}
	}
	if planPayload == nil || logPayload == nil {
		t.Fatalf("应同时拉到 plan 与 log, got plan=%v log=%v", planPayload != nil, logPayload != nil)
	}

	// review_plan（proto 消息，protojson）：next_review_at RFC3339、mastery 枚举名
	assertRFC3339(t, planPayload, "next_review_at")
	assertString(t, planPayload, "mastery", "UNMASTERED")
	// review_log（sqlc 行）：reviewed_at RFC3339、grade 字符串名
	assertRFC3339(t, logPayload, "reviewed_at")
	assertString(t, logPayload, "grade", "FUZZY")
}
