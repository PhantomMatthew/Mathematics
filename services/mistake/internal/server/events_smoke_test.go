package server_test

// 事件冒烟测试：outbox 生产（mistake.created / mistake.confirmed）与
// mistake.recognized 消费幂等。SMOKE_DATABASE_URL 门控，默认跳过。

import (
	"context"
	"encoding/json"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/mistake/internal/server"
)

func smokePool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	pool, err := pgxpool.New(context.Background(), dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	t.Cleanup(pool.Close)
	return pool
}

func smokeUser(t *testing.T, pool *pgxpool.Pool) uuid.UUID {
	t.Helper()
	uid := uuid.New()
	ctx := context.Background()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "9"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatalf("insert subject: %v", err)
	}
	return uid
}

// fetchOutbox 取指定类型最新一条 outbox 事件载荷。
func fetchOutbox(t *testing.T, pool *pgxpool.Pool, eventType, mistakeID string) map[string]any {
	t.Helper()
	var payload []byte
	err := pool.QueryRow(context.Background(),
		`SELECT payload FROM outbox_events WHERE event_type = $1 ORDER BY occurred_at DESC LIMIT 1`,
		eventType).Scan(&payload)
	if err != nil {
		t.Fatalf("fetch outbox %s: %v", eventType, err)
	}
	var m map[string]any
	if err := json.Unmarshal(payload, &m); err != nil {
		t.Fatalf("decode outbox payload: %v", err)
	}
	if m["mistake_id"] != mistakeID {
		t.Fatalf("%s payload mistake_id = %v, want %s", eventType, m["mistake_id"], mistakeID)
	}
	return m
}

func TestMistakeCreatedOutboxSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	srv := server.NewMistakeServer(pool)

	mistakeID := uuid.New()
	resp, err := srv.SyncPush(smokeCtx(uid), &mistakev1.SyncPushRequest{Mutations: []*mistakev1.Mutation{{
		MutationId: uuid.New().String(), EntityType: "mistake", EntityId: mistakeID.String(),
		Op: "create", ClientUpdatedAt: timestamppb.Now(),
		Payload: json.RawMessage(`{"subject_id":1,"content":{"stem_text":"拍照题","images":["oss://img/1.jpg","oss://img/2.jpg"]},"kp_ids":[],"tag_ids":[]}`),
	}}})
	if err != nil {
		t.Fatalf("SyncPush: %v", err)
	}
	if got := resp.Results[0].Status; got != "applied" {
		t.Fatalf("create status = %s (%s)", got, resp.Results[0].Message)
	}

	m := fetchOutbox(t, pool, eventbus.TopicMistakeCreated, mistakeID.String())
	if m["image_url"] != "oss://img/1.jpg" {
		t.Fatalf("image_url = %v, want 第一张 images", m["image_url"])
	}
	if m["subject_id"] != float64(1) {
		t.Fatalf("subject_id = %v, want 1", m["subject_id"])
	}
}

func TestConfirmOcrOutboxSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	srv := server.NewMistakeServer(pool)
	ctx := context.Background()

	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1,$2,1,'{"stem_text":"待确认"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}

	if _, err := srv.ConfirmOcr(smokeCtx(uid), &mistakev1.ConfirmOcrRequest{
		Id:       mistakeID.String(),
		Content:  &commonv1.ProblemContent{StemText: "确认后内容"},
		KpIds:    nil,
		Accepted: true,
	}); err != nil {
		t.Fatalf("ConfirmOcr: %v", err)
	}

	fetchOutbox(t, pool, eventbus.TopicMistakeConfirmed, mistakeID.String())
}

func TestRecognizedConsumerSmoke(t *testing.T) {
	pool := smokePool(t)
	uid := smokeUser(t, pool)
	ctx := context.Background()

	var kpID int64
	if err := pool.QueryRow(ctx,
		`INSERT INTO knowledge_points (subject_id, name, level) VALUES (1, '消费测试知识点', 3) RETURNING id`).Scan(&kpID); err != nil {
		t.Fatalf("insert kp: %v", err)
	}
	mistakeID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1,$2,1,'{"stem_text":"原始"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}

	ev, err := eventbus.NewEvent(eventbus.TopicMistakeRecognized, map[string]any{
		"mistake_id":       mistakeID.String(),
		"recognized":       json.RawMessage(`{"stem_text":"识别结果","answer":"42"}`),
		"suggested_kp_ids": []int64{kpID},
	})
	if err != nil {
		t.Fatalf("new event: %v", err)
	}

	consumer := server.NewRecognizedConsumer(pool)
	if err := consumer.Handle(ctx, ev); err != nil {
		t.Fatalf("first handle: %v", err)
	}

	// 落库断言：内容回写 + 状态 DONE + 推荐知识点（未确认）
	var stem, ocrStatus string
	if err := pool.QueryRow(ctx,
		`SELECT content->>'stem_text', ocr_status FROM mistakes WHERE id = $1`, mistakeID).
		Scan(&stem, &ocrStatus); err != nil {
		t.Fatalf("reload mistake: %v", err)
	}
	if stem != "识别结果" || ocrStatus != "DONE" {
		t.Fatalf("stem=%q ocr_status=%q, want 识别结果/DONE", stem, ocrStatus)
	}
	var confirmed bool
	if err := pool.QueryRow(ctx,
		`SELECT confirmed FROM mistake_kps WHERE mistake_id = $1 AND kp_id = $2`, mistakeID, kpID).
		Scan(&confirmed); err != nil {
		t.Fatalf("suggested kp: %v", err)
	}
	if confirmed {
		t.Fatal("推荐知识点应为未确认（confirmed=false）")
	}

	// 幂等：同一 event_id 重放返回成功且不重复落库
	if err := consumer.Handle(ctx, ev); err != nil {
		t.Fatalf("duplicate handle: %v", err)
	}
	var n int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM processed_events WHERE event_id = $1 AND consumer = 'mistake-svc'`, ev.ID).
		Scan(&n); err != nil {
		t.Fatalf("count processed: %v", err)
	}
	if n != 1 {
		t.Fatalf("processed_events rows = %d, want 1", n)
	}
}
