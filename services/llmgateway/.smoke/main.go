package main

import (
	"context"
	"fmt"
	"log"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/services/llmgateway/internal/metering"
	"github.com/phantommatthew/mathematics/services/llmgateway/internal/repo/sqlcdb"
)

func main() {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, "postgres://postgres:postgres@localhost:55432/mistakes_llmgateway?sslmode=disable")
	if err != nil {
		log.Fatal(err)
	}
	defer pool.Close()

	uid := uuid.New()
	m := metering.New(pool)
	m.Record(metering.Entry{UserID: uid, HasUser: true, TaskType: "generate_variant", Provider: "deepseek", Model: "deepseek-chat", PromptTokens: 100, OutputTokens: 50, CostMicroUSD: 20, LatencyMs: 120, Success: true})
	m.Record(metering.Entry{UserID: uid, HasUser: true, TaskType: "verify_answer", Provider: "qwen", Model: "qwen-plus", PromptTokens: 200, OutputTokens: 80, CostMicroUSD: 30, LatencyMs: 90, Success: true})
	m.Record(metering.Entry{UserID: uid, HasUser: true, TaskType: "generate_variant", Provider: "deepseek", Model: "deepseek-chat", LatencyMs: 30, Success: false})
	m.Record(metering.Entry{TaskType: "grade_answer", Provider: "deepseek", Model: "deepseek-chat", Success: true}) // 匿名
	m.Close()

	q := sqlcdb.New(pool)
	n, err := q.CountUserSuccessfulCallsToday(ctx, pgtype.UUID{Bytes: uid, Valid: true})
	if err != nil {
		log.Fatal(err)
	}
	if n != 2 {
		log.Fatalf("quota count = %d, want 2", n)
	}
	fmt.Println("quota count ok: 2 successful calls today (1 failure + 1 anonymous excluded)")

	from := time.Now().Add(-time.Hour)
	to := time.Now().Add(time.Hour)
	rows, err := q.UsageStatsByProvider(ctx, sqlcdb.UsageStatsByProviderParams{CreatedAt: from, CreatedAt_2: to})
	if err != nil {
		log.Fatal(err)
	}
	for _, r := range rows {
		fmt.Printf("provider=%s calls=%d prompt=%d output=%d cost=%d rate=%.2f\n", r.Key, r.Calls, r.PromptTokens, r.OutputTokens, r.CostMicroUsd, r.SuccessRate)
	}
	mrows, err := q.UsageStatsByModel(ctx, sqlcdb.UsageStatsByModelParams{CreatedAt: from, CreatedAt_2: to})
	if err != nil {
		log.Fatal(err)
	}
	for _, r := range mrows {
		fmt.Printf("model=%s calls=%d rate=%.2f\n", r.Key, r.Calls, r.SuccessRate)
	}
	trows, err := q.UsageStatsByTaskType(ctx, sqlcdb.UsageStatsByTaskTypeParams{CreatedAt: from, CreatedAt_2: to})
	if err != nil {
		log.Fatal(err)
	}
	for _, r := range trows {
		fmt.Printf("task=%s calls=%d\n", r.Key, r.Calls)
	}
	if len(rows) != 2 || len(trows) != 3 {
		log.Fatalf("unexpected bucket counts: provider=%d task=%d", len(rows), len(trows))
	}
	fmt.Println("SMOKE OK")
}
