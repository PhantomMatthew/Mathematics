package server_test

// 冒烟测试：SubmitAnswers 判分完成后，同事务落 outbox 的 practice.graded 事件
// 行数与已判分题数一致，载荷含 user_id / mistake_id / is_correct / attempt_id；
// 待 LLM 判分的主观题不发事件（SMOKE_DATABASE_URL 启用，默认跳过）。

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

// setupMixedSet 建一套两题的套卷：item1 客观题（answer=42）、item2 主观题（长答案）。
// 返回 (setID, objectiveItemID, subjectiveItemID, mistakeID)。
func setupMixedSet(t *testing.T, ctx context.Context, pool *pgxpool.Pool, uid uuid.UUID) (uuid.UUID, uuid.UUID, uuid.UUID, uuid.UUID) {
	t.Helper()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "5"+uid.String()[:10]); err != nil {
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
	var objProblemID, subProblemID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO generated_problems (task_id, user_id, mistake_id, content, confidence_score, verify_method, subject_id)
		 VALUES ($1, $2, $3, '{"stem_text":"客观变式","answer":"42","analysis":"略"}', 0.9, 'CROSS_MODEL', 1) RETURNING id`,
		taskID, uid, mistakeID).Scan(&objProblemID); err != nil {
		t.Fatalf("insert objective problem: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO generated_problems (task_id, user_id, mistake_id, content, confidence_score, verify_method, subject_id)
		 VALUES ($1, $2, $3, '{"stem_text":"主观变式","answer":"需要分情况讨论：当 x 大于零时取正值，否则取负并验证端点是否可取","analysis":"略"}', 0.9, 'CROSS_MODEL', 1) RETURNING id`,
		taskID, uid, mistakeID).Scan(&subProblemID); err != nil {
		t.Fatalf("insert subjective problem: %v", err)
	}
	var setID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_sets (user_id, source, status, total_count) VALUES ($1, 'MANUAL', 'IN_PROGRESS', 2) RETURNING id`,
		uid).Scan(&setID); err != nil {
		t.Fatalf("insert set: %v", err)
	}
	var objItemID, subItemID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_items (set_id, problem_id, mistake_id, seq) VALUES ($1, $2, $3, 1) RETURNING id`,
		setID, objProblemID, mistakeID).Scan(&objItemID); err != nil {
		t.Fatalf("insert objective item: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_items (set_id, problem_id, mistake_id, seq) VALUES ($1, $2, $3, 2) RETURNING id`,
		setID, subProblemID, mistakeID).Scan(&subItemID); err != nil {
		t.Fatalf("insert subjective item: %v", err)
	}
	return setID, objItemID, subItemID, mistakeID
}

func TestSubmitAnswersPublishesPracticeGraded(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	setID, objItemID, subItemID, mistakeID := setupMixedSet(t, ctx, pool, uid)

	srv := server.NewPracticeServer(pool, nil, server.WithSubjectProvider(smokeSubjectProfiles{}))
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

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
	if resp.GradedAuto != 1 || resp.PendingLlm != 1 {
		t.Fatalf("判分计数错误: graded_auto=%d pending_llm=%d", resp.GradedAuto, resp.PendingLlm)
	}

	// 核心断言：outbox 中该用户的 practice.graded 行数 = 已判分题数（主观题 pending 不发）
	var gradedEvents int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_type = 'practice.graded' AND payload->>'user_id' = $1`,
		uid.String()).Scan(&gradedEvents); err != nil {
		t.Fatalf("count outbox: %v", err)
	}
	if gradedEvents != int(resp.GradedAuto) {
		t.Fatalf("practice.graded 应 %d 条, got %d", resp.GradedAuto, gradedEvents)
	}

	// 载荷校验：user_id / mistake_id / is_correct / attempt_id
	var payload []byte
	if err := pool.QueryRow(ctx,
		`SELECT payload FROM outbox_events WHERE event_type = 'practice.graded' AND payload->>'user_id' = $1`,
		uid.String()).Scan(&payload); err != nil {
		t.Fatalf("load payload: %v", err)
	}
	var p struct {
		UserID    string `json:"user_id"`
		MistakeID string `json:"mistake_id"`
		IsCorrect bool   `json:"is_correct"`
		AttemptID string `json:"attempt_id"`
	}
	if err := json.Unmarshal(payload, &p); err != nil {
		t.Fatalf("decode payload: %v", err)
	}
	if p.UserID != uid.String() {
		t.Fatalf("user_id = %s, want %s", p.UserID, uid)
	}
	if p.MistakeID != mistakeID.String() {
		t.Fatalf("mistake_id = %s, want %s", p.MistakeID, mistakeID)
	}
	if !p.IsCorrect {
		t.Fatal("is_correct 应为 true（答案 42 命中）")
	}
	attemptID, err := uuid.Parse(p.AttemptID)
	if err != nil {
		t.Fatalf("attempt_id 非法: %v", err)
	}
	var attemptOK bool
	if err := pool.QueryRow(ctx,
		`SELECT is_correct FROM practice_attempts WHERE id = $1`, attemptID).Scan(&attemptOK); err != nil {
		t.Fatalf("事件 attempt_id 应指向真实作答: %v", err)
	}
	if !attemptOK {
		t.Fatal("attempt 记录 is_correct 应为 true")
	}

	// 事件应滞留待投递（relay 未跑）
	var published int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_type = 'practice.graded' AND payload->>'user_id' = $1 AND published_at IS NOT NULL`,
		uid.String()).Scan(&published); err != nil {
		t.Fatal(err)
	}
	if published != 0 {
		t.Fatalf("未经 relay 不应已投递, got %d", published)
	}
}

// SubmitAnswers 幂等：客户端 attempt_id 为锚点——同一作答重复提交（重试/双击复用
// 同一 attempt_id）不重复判分、不重复发事件、不重复插 attempt。
func TestSubmitAnswersIdempotent(t *testing.T) {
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
	req := &practicev1.SubmitAnswersRequest{
		SetId: setID.String(),
		Answers: []*practicev1.Answer{
			{ItemId: objItemID.String(), UserAnswer: "42", AttemptId: uuid.NewString()},
			{ItemId: subItemID.String(), UserAnswer: "分情况讨论", AttemptId: uuid.NewString()},
		},
	}
	if _, err := srv.SubmitAnswers(sctx, req); err != nil {
		t.Fatalf("首次提交: %v", err)
	}
	// 重复提交：同一 attempt_id 重放（网络重试场景）
	resp2, err := srv.SubmitAnswers(sctx, req)
	if err != nil {
		t.Fatalf("重复提交: %v", err)
	}
	if resp2.GradedAuto != 0 || resp2.PendingLlm != 1 {
		t.Fatalf("重复提交不应重判，但仍应报告待判作答: graded_auto=%d pending_llm=%d", resp2.GradedAuto, resp2.PendingLlm)
	}
	var attempts, events int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM practice_attempts WHERE user_id = $1`, uid).Scan(&attempts); err != nil {
		t.Fatal(err)
	}
	if attempts != 2 {
		t.Fatalf("应恰好 2 条 attempt（每题一条）, got %d", attempts)
	}
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_type = 'practice.graded' AND payload->>'user_id' = $1`,
		uid.String()).Scan(&events); err != nil {
		t.Fatal(err)
	}
	if events != 1 {
		t.Fatalf("practice.graded 应恰好 1 条（重复提交不重发）, got %d", events)
	}
}

// GetResult 脱敏与 GetPracticeSet 对齐：套卷未 FINISHED 时不泄答案/解析。
func TestGetResultMasksBeforeFinish(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	setID, objItemID, _, _ := setupMixedSet(t, ctx, pool, uid)
	srv := server.NewPracticeServer(pool, nil)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})

	// 未交卷（READY）：GetResult 不得含答案
	res, err := srv.GetResult(sctx, &practicev1.GetResultRequest{Id: setID.String()})
	if err != nil {
		t.Fatalf("GetResult: %v", err)
	}
	for _, it := range res.Items {
		if it.Problem.GetAnswer() != "" || it.Problem.GetAnalysis() != "" {
			t.Fatalf("未交卷泄答案: item=%s answer=%q", it.ItemId, it.Problem.GetAnswer())
		}
	}

	// 交卷完结后：答案可见
	if _, err := pool.Exec(ctx, `UPDATE practice_sets SET status='FINISHED', finished_at=now() WHERE id=$1`, setID); err != nil {
		t.Fatal(err)
	}
	res, err = srv.GetResult(sctx, &practicev1.GetResultRequest{Id: setID.String()})
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, it := range res.Items {
		if it.ItemId == objItemID.String() && it.Problem.GetAnswer() == "42" {
			found = true
		}
	}
	if !found {
		t.Fatal("完结后 GetResult 应含答案")
	}
}

func TestGetResultGradingComment(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	uid := uuid.New()
	setID, _, itemID, _ := setupMixedSet(t, ctx, pool, uid)
	srv := server.NewPracticeServer(pool, nil)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	attemptID := uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO practice_attempts (id,item_id,problem_id,user_id,user_answer)
		 SELECT $1,id,problem_id,$2,'student answer' FROM practice_items WHERE id=$3`,
		attemptID, uid, itemID); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name    string
		correct any
		by      any
		comment any
		want    string
	}{
		{"pending", nil, nil, nil, ""},
		{"legacy", true, "LLM", nil, ""},
		{"objective", true, "AUTO", nil, ""},
		{"blank", false, "LLM", "", ""},
		{"pending with stored comment", nil, nil, "must not reveal", ""},
		{"dead letter with stored comment", nil, "REVIEW", "must not reveal", ""},
		{"correct", true, "LLM", "等价推导，步骤完整", "等价推导，步骤完整"},
		{"incorrect", false, "LLM", "遗漏 x=0 的情况", "遗漏 x=0 的情况"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := pool.Exec(ctx,
				`UPDATE practice_attempts SET is_correct=$2,graded_by=$3,grading_comment=$4 WHERE id=$1`,
				attemptID, tc.correct, tc.by, tc.comment); err != nil {
				t.Fatal(err)
			}
			for _, state := range []string{"GENERATING", "READY", "IN_PROGRESS", "FINISHED"} {
				if _, err := pool.Exec(ctx, `UPDATE practice_sets SET status=$2 WHERE id=$1`, setID, state); err != nil {
					t.Fatal(err)
				}
				res, err := srv.GetResult(sctx, &practicev1.GetResultRequest{Id: setID.String()})
				if err != nil {
					t.Fatal(err)
				}
				found := false
				for _, item := range res.Items {
					want := ""
					if item.ItemId == itemID.String() {
						found = true
						if state == "FINISHED" {
							want = tc.want
						}
					}
					if item.GradingComment != want {
						t.Fatalf("state=%s item=%s comment=%q, want %q", state, item.ItemId, item.GradingComment, want)
					}
				}
				if !found {
					t.Fatal("attempt item missing from result")
				}
			}
		})
	}
}
