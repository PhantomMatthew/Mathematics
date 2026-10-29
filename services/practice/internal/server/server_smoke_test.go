package server_test

// 冒烟测试：真实 Postgres 上的 practice_data 同步闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：SyncPush 落库/幂等/逐条裁决、SyncPull 四类实体去重合并升序、has_more 分页、
// CURSOR_EXPIRED、mistake-svc 客户端缺失时的拒绝路径。

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/phantommatthew/mathematics/pkg/auth"

	practicev1 "github.com/phantommatthew/mathematics/gen/practice/v1"
	"github.com/phantommatthew/mathematics/services/practice/internal/server"
)

// setupPracticeGraph 插入 user → mistake → generation_task → generated_problem
// → practice_set → practice_item 链路，返回各实体 ID。
func setupPracticeGraph(t *testing.T, ctx context.Context, pool *pgxpool.Pool, uid uuid.UUID) (itemID, problemID uuid.UUID) {
	t.Helper()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "3"+uid.String()[:10]); err != nil {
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
	var taskID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO generation_tasks (user_id, mistake_id, gen_type, count) VALUES ($1, $2, 'VARIANT', 2) RETURNING id`,
		uid, mistakeID).Scan(&taskID); err != nil {
		t.Fatalf("insert task: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO generated_problems (task_id, user_id, mistake_id, content, confidence_score, verify_method, subject_id)
		 VALUES ($1, $2, $3, '{"stem_text":"变式","answer":"42","analysis":"略"}', 0.9, 'CROSS_MODEL', 1) RETURNING id`,
		taskID, uid, mistakeID).Scan(&problemID); err != nil {
		t.Fatalf("insert problem: %v", err)
	}
	var setID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_sets (user_id, source, total_count) VALUES ($1, 'MANUAL', 1) RETURNING id`,
		uid).Scan(&setID); err != nil {
		t.Fatalf("insert set: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_items (set_id, problem_id, mistake_id, seq) VALUES ($1, $2, $3, 1) RETURNING id`,
		setID, problemID, mistakeID).Scan(&itemID); err != nil {
		t.Fatalf("insert item: %v", err)
	}
	return itemID, problemID
}

func TestPracticeSyncSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	itemID, problemID := setupPracticeGraph(t, ctx, pool, uid)

	srv := server.NewPracticeServer(pool, nil) // nil mistake client：本用例不触达 mistake-svc
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// 1. SyncPush：正常作答 → applied
	mutationID := uuid.New().String()
	push, err := srv.SyncPush(sctx, &practicev1.SyncPushRequest{Mutations: []*practicev1.AttemptMutation{
		{
			MutationId:  mutationID,
			ItemId:      itemID.String(),
			ProblemId:   problemID.String(),
			UserAnswer:  "42",
			DurationMs:  1500,
			AttemptedAt: timestamppb.New(time.Now()),
		},
	}})
	if err != nil {
		t.Fatalf("SyncPush: %v", err)
	}
	if len(push.Results) != 1 || push.Results[0].Status != "applied" || push.Results[0].SyncSeq <= 0 {
		t.Fatalf("push 结果错误: %+v", push.Results)
	}

	// 2. 幂等重放 → duplicate，且不产生第二条 attempt
	push2, err := srv.SyncPush(sctx, &practicev1.SyncPushRequest{Mutations: []*practicev1.AttemptMutation{
		{MutationId: mutationID, ItemId: itemID.String(), ProblemId: problemID.String(), UserAnswer: "42"},
	}})
	if err != nil {
		t.Fatalf("SyncPush replay: %v", err)
	}
	if push2.Results[0].Status != "duplicate" {
		t.Fatalf("重放应为 duplicate, got %s", push2.Results[0].Status)
	}
	var attemptCount int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM practice_attempts WHERE id = $1`, mutationID).Scan(&attemptCount); err != nil {
		t.Fatal(err)
	}
	if attemptCount != 1 {
		t.Fatalf("attempt 应只有 1 条, got %d", attemptCount)
	}

	// 3. 逐条裁决：坏 mutation_id → error；未知 item_id（FK 违例）→ error；好条目照常 applied
	push3, err := srv.SyncPush(sctx, &practicev1.SyncPushRequest{Mutations: []*practicev1.AttemptMutation{
		{MutationId: "not-a-uuid", ItemId: itemID.String(), ProblemId: problemID.String()},
		{MutationId: uuid.New().String(), ItemId: uuid.New().String(), ProblemId: problemID.String()},
		{MutationId: uuid.New().String(), ItemId: itemID.String(), ProblemId: problemID.String(), UserAnswer: "43"},
	}})
	if err != nil {
		t.Fatalf("SyncPush mixed: %v", err)
	}
	if push3.Results[0].Status != "error" || push3.Results[0].Code != "VALIDATION_FAILED" {
		t.Fatalf("坏 mutation_id 应 VALIDATION_FAILED: %+v", push3.Results[0])
	}
	if push3.Results[1].Status != "error" || push3.Results[1].Code != "VALIDATION_FAILED" {
		t.Fatalf("未知 item_id 应 VALIDATION_FAILED: %+v", push3.Results[1])
	}
	if push3.Results[2].Status != "applied" {
		t.Fatalf("好条目应 applied: %+v", push3.Results[2])
	}

	// 4. SyncPull：四类实体各一条，按 sync_seq 升序
	pull, err := srv.SyncPull(sctx, &practicev1.SyncPullRequest{Cursor: 0, Limit: 500})
	if err != nil {
		t.Fatalf("SyncPull: %v", err)
	}
	var lastSeq int64
	seen := map[string]int{}
	for _, ch := range pull.Changes {
		if ch.SyncSeq < lastSeq {
			t.Fatal("changes 未按 sync_seq 升序")
		}
		lastSeq = ch.SyncSeq
		seen[ch.EntityType]++
	}
	for _, et := range []string{"generated_problem", "practice_set", "practice_item"} {
		if seen[et] != 1 {
			t.Fatalf("%s 应去重为 1 条, got %d", et, seen[et])
		}
	}
	if seen["practice_attempt"] != 2 { // 第 1 步 + 第 3 步各一条
		t.Fatalf("practice_attempt 应为 2 条, got %d", seen["practice_attempt"])
	}
	if pull.HasMore {
		t.Fatal("全量拉取不应 has_more")
	}
	if pull.NextCursor != lastSeq {
		t.Fatalf("next_cursor = %d, want %d", pull.NextCursor, lastSeq)
	}

	// 5. 分页：limit=2 循环拉取，合计与全量一致且页间单调
	p1, err := srv.SyncPull(sctx, &practicev1.SyncPullRequest{Cursor: 0, Limit: 2})
	if err != nil {
		t.Fatalf("SyncPull page1: %v", err)
	}
	if !p1.HasMore || len(p1.Changes) != 2 {
		t.Fatalf("第一页应 2 条且 has_more: %+v", p1)
	}
	paged := len(p1.Changes)
	cursor, prev := p1.NextCursor, p1.NextCursor
	for pages := 0; p1.HasMore && pages < 10; pages++ {
		p1, err = srv.SyncPull(sctx, &practicev1.SyncPullRequest{Cursor: cursor, Limit: 2})
		if err != nil {
			t.Fatalf("SyncPull 续拉: %v", err)
		}
		if len(p1.Changes) > 0 && p1.Changes[0].SyncSeq <= prev {
			t.Fatal("续拉 sync_seq 应大于上一页游标")
		}
		paged += len(p1.Changes)
		cursor = p1.NextCursor
	}
	if p1.HasMore {
		t.Fatal("续拉应收敛（has_more=false）")
	}
	if paged != len(pull.Changes) {
		t.Fatalf("分页合计 %d 条, 全量 %d 条", paged, len(pull.Changes))
	}

	// 6. mistake-svc 客户端缺失：KP 组卷与答错转错题拒绝
	if _, err := srv.CreatePracticeSet(sctx, &practicev1.CreatePracticeSetRequest{
		Source: practicev1.PracticeSource_KP, KpId: 1,
	}); status.Code(err) != codes.Unimplemented {
		t.Fatalf("KP 无客户端应 Unimplemented, got %v", err)
	}
	if _, err := srv.ConvertItemToMistake(sctx, &practicev1.ConvertItemToMistakeRequest{
		ItemId: itemID.String(),
	}); status.Code(err) != codes.Unimplemented {
		t.Fatalf("Convert 无客户端应 Unimplemented, got %v", err)
	}
}

func TestPracticeSyncCursorExpired(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	// A user's first remaining row is not a retention boundary.
	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "4"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	var minSeq int64
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_sets (user_id, source, total_count) VALUES ($1, 'MANUAL', 1) RETURNING sync_seq`,
		uid).Scan(&minSeq); err != nil {
		t.Fatalf("insert set: %v", err)
	}
	if minSeq <= 1 {
		t.Skipf("序列尚未推进（min=%d），无法构造过期游标", minSeq)
	}

	srv := server.NewPracticeServer(pool, nil)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	if _, err := srv.SyncPull(sctx, &practicev1.SyncPullRequest{Cursor: minSeq - 1, Limit: 100}); err != nil {
		t.Fatalf("uncleaned history must not expire: %v", err)
	}
	var oldFloor int64
	if err := pool.QueryRow(ctx, `SELECT min_cursor FROM sync_retention WHERE scope='practice_data'`).Scan(&oldFloor); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `UPDATE sync_retention SET min_cursor=$1 WHERE scope='practice_data'`, minSeq); err != nil {
		t.Fatal(err)
	}
	defer pool.Exec(ctx, `UPDATE sync_retention SET min_cursor=$1 WHERE scope='practice_data'`, oldFloor)
	_, err = srv.SyncPull(sctx, &practicev1.SyncPullRequest{Cursor: minSeq - 1, Limit: 100})
	if status.Code(err) != codes.FailedPrecondition {
		t.Fatalf("应 FailedPrecondition, got %v", err)
	}
	if !strings.Contains(status.Convert(err).Message(), "CURSOR_EXPIRED") {
		t.Fatalf("错误信息应含 CURSOR_EXPIRED: %v", err)
	}
}
