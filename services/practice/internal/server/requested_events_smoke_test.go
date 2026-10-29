package server_test

// 冒烟测试：worker 事件触发的生产侧——
// CreatePracticeSet 组卷落任务后同事务发 generation.requested；
// SubmitAnswers 有主观题待判（pendingLLM>0）时同事务发 grading.requested，
// 全客观题交卷则不发（SMOKE_DATABASE_URL 启用，默认跳过）。

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/auth"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

// requestedPayload generation.requested / grading.requested 共用载荷结构。
type requestedPayload struct {
	UserID string `json:"user_id"`
	SetID  string `json:"set_id"`
}

// assertRequestedEvent 断言 outbox 中该用户指定 topic 恰好 1 条、载荷与 key 正确、滞留待投递。
func assertRequestedEvent(t *testing.T, ctx context.Context, pool *pgxpool.Pool, topic string, uid, setID uuid.UUID) {
	t.Helper()
	var payload []byte
	var key string
	if err := pool.QueryRow(ctx,
		`SELECT payload, message_key FROM outbox_events
		 WHERE event_type = $1 AND payload->>'user_id' = $2 AND published_at IS NULL`,
		topic, uid.String()).Scan(&payload, &key); err != nil {
		t.Fatalf("%s 事件缺失: %v", topic, err)
	}
	var p requestedPayload
	if err := json.Unmarshal(payload, &p); err != nil {
		t.Fatalf("decode payload: %v", err)
	}
	if p.UserID != uid.String() || p.SetID != setID.String() {
		t.Fatalf("载荷错误: %+v, want user=%s set=%s", p, uid, setID)
	}
	if key != uid.String() {
		t.Fatalf("message_key = %s, want user_id %s", key, uid)
	}
}

func TestCreatePracticeSetPublishesGenerationRequested(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "8"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"原题"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}

	srv := server.NewPracticeServer(pool, nil)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	resp, err := srv.CreatePracticeSet(sctx, &practicev1.CreatePracticeSetRequest{
		Source:     practicev1.PracticeSource_MANUAL,
		MistakeIds: []string{mistakeID.String()},
		PerMistake: 2,
	})
	if err != nil {
		t.Fatalf("CreatePracticeSet: %v", err)
	}
	setID, err := uuid.Parse(resp.SetId)
	if err != nil {
		t.Fatalf("set_id 非法: %v", err)
	}

	// 组卷任务落库同事务发 generation.requested，载荷 user_id/set_id、key=user_id
	assertRequestedEvent(t, ctx, pool, "generation.requested", uid, setID)
}

func TestSubmitAnswersPublishesGradingRequested(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	setID, objItemID, subItemID, _ := setupMixedSet(t, ctx, pool, uid)

	srv := server.NewPracticeServer(pool, nil, server.WithSubjectProvider(smokeSubjectProfiles{}))
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// 交卷含主观题 → pendingLLM=1 → grading.requested
	resp, err := srv.SubmitAnswers(sctx, &practicev1.SubmitAnswersRequest{
		SetId: setID.String(),
		Answers: []*practicev1.Answer{
			{ItemId: objItemID.String(), UserAnswer: "42", DurationMs: 1200},
			{ItemId: subItemID.String(), UserAnswer: "x 的绝对值", DurationMs: 3000},
		},
	})
	if err != nil {
		t.Fatalf("SubmitAnswers: %v", err)
	}
	if resp.PendingLlm != 1 {
		t.Fatalf("pending_llm 应 1, got %d", resp.PendingLlm)
	}
	assertRequestedEvent(t, ctx, pool, "grading.requested", uid, setID)

	// 对照：纯客观题交卷（pendingLLM=0）不发 grading.requested
	uid2 := uuid.New()
	setID2, objItemID2, _, _ := setupMixedSet(t, ctx, pool, uid2)
	sctx2 := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid2})
	resp2, err := srv.SubmitAnswers(sctx2, &practicev1.SubmitAnswersRequest{
		SetId: setID2.String(),
		Answers: []*practicev1.Answer{
			{ItemId: objItemID2.String(), UserAnswer: "42", DurationMs: 800},
		},
	})
	if err != nil {
		t.Fatalf("SubmitAnswers(纯客观题): %v", err)
	}
	if resp2.PendingLlm != 0 {
		t.Fatalf("pending_llm 应 0, got %d", resp2.PendingLlm)
	}
	var n int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_type = 'grading.requested' AND payload->>'user_id' = $1`,
		uid2.String()).Scan(&n); err != nil {
		t.Fatal(err)
	}
	if n != 0 {
		t.Fatalf("纯客观题交卷不应发 grading.requested, got %d", n)
	}
}
