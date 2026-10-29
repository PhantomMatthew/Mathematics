package worker

// 冒烟测试：assembleSet 置 READY 后同事务落 generation.completed outbox 事件，
// 载荷含 user_id / set_id / total_count（SMOKE_DATABASE_URL 启用，默认跳过）。

import (
	"context"
	"encoding/json"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
)

func smokeDSN(t *testing.T) string {
	t.Helper()
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	return dsn
}

func TestAssembleSetPublishesGenerationCompleted(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	// 链路：user → mistake → generation_task（挂套卷）→ generated_problem（ACTIVE）
	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "6"+uid.String()[:10]); err != nil {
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
	var setID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_sets (user_id, source, total_count) VALUES ($1, 'MANUAL', 2) RETURNING id`,
		uid).Scan(&setID); err != nil {
		t.Fatalf("insert set: %v", err)
	}
	var taskID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO generation_tasks (user_id, mistake_id, gen_type, count, practice_set_id) VALUES ($1, $2, 'VARIANT', 1, $3) RETURNING id`,
		uid, mistakeID, setID).Scan(&taskID); err != nil {
		t.Fatalf("insert task: %v", err)
	}
	// embedding 留 NULL：真实 pgvector schema 下本用例不经向量列；所有读路径均显式列清单，
	// NULL 不参与任何扫描（语义去重查询有 WHERE embedding IS NOT NULL 兜底）
	if _, err := pool.Exec(ctx,
		`INSERT INTO generated_problems (task_id, user_id, mistake_id, content, confidence_score, verify_method)
		 VALUES ($1, $2, $3, '{"stem_text":"变式","answer":"42"}', 0.9, 'CROSS_MODEL')`,
		taskID, uid, mistakeID); err != nil {
		t.Fatalf("insert problem: %v", err)
	}

	w := New(pool, nil) // 不经 pipeline，直接测组装 + 发事件
	if err := w.assembleSet(ctx, pgtype.UUID{Bytes: setID, Valid: true}); err != nil {
		t.Fatalf("assembleSet: %v", err)
	}

	// 套卷 READY + 题目入卷
	var status string
	if err := pool.QueryRow(ctx, `SELECT status FROM practice_sets WHERE id = $1`, setID).Scan(&status); err != nil {
		t.Fatal(err)
	}
	if status != "READY" {
		t.Fatalf("status = %s, want READY", status)
	}
	var itemCount int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM practice_items WHERE set_id = $1`, setID).Scan(&itemCount); err != nil {
		t.Fatal(err)
	}
	if itemCount != 1 {
		t.Fatalf("practice_items 应 1 条, got %d", itemCount)
	}

	// generation.completed 事件落 outbox（同事务），载荷字段校验
	var payload []byte
	if err := pool.QueryRow(ctx,
		`SELECT payload FROM outbox_events WHERE event_type = 'generation.completed' AND payload->>'set_id' = $1`,
		setID.String()).Scan(&payload); err != nil {
		t.Fatalf("generation.completed 事件缺失: %v", err)
	}
	var p struct {
		UserID     string `json:"user_id"`
		SetID      string `json:"set_id"`
		TotalCount int32  `json:"total_count"`
	}
	if err := json.Unmarshal(payload, &p); err != nil {
		t.Fatalf("decode payload: %v", err)
	}
	if p.UserID != uid.String() || p.SetID != setID.String() || p.TotalCount != 2 {
		t.Fatalf("载荷错误: %+v", p)
	}
}
