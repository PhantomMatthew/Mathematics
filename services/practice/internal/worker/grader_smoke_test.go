package worker

// 冒烟测试：主观题判分全链路——LLM 判分 → 条件回写 → practice.graded 事件 → 套卷完结算分
// （SMOKE_DATABASE_URL 启用，默认跳过；复用 worker_smoke_test.go 的 smokeDSN）。

import (
	"context"
	"encoding/json"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

// findRow 在待判批次中按 attempt ID 找行，找不到返回 nil。
func findRow(rows []sqlcdb.ListPendingAttemptsRow, id uuid.UUID) *sqlcdb.ListPendingAttemptsRow {
	for i := range rows {
		if rows[i].ID == id {
			return &rows[i]
		}
	}
	return nil
}

// fakeGraderLLM 实现 pipeline.LLMClient：校验任务类型后返回固定判分结果。
type fakeGraderLLM struct {
	content  string
	taskType string
	err      error
	system   string
	user     string
}

func (f *fakeGraderLLM) Chat(_ context.Context, taskType, _, system, user, _ string) (string, string, error) {
	f.taskType = taskType
	f.system, f.user = system, user
	if f.err != nil {
		return "", "", f.err
	}
	return f.content, "fake-provider", nil
}

// newTestGrader 测试用 grader：批次放大到 1000，脏库下历史遗留待判作答
// （如同步冒烟测试上行产生的）不会把本测试的行挤出批次。
func newTestGrader(pool *pgxpool.Pool, llm *fakeGraderLLM) *Grader {
	g := NewGrader(pool, llm).WithSubjectProvider(workerSubjectProfiles{})
	g.batchSize = 1000
	return g
}

// insertPendingAttempt 链路：user → mistake → set(IN_PROGRESS) → task → problem(主观题) → item → attempt(未判分)。
// 返回 attempt 行与所属 set/mistake，供 grader.gradeOne 直接消费。
func insertPendingAttempt(t *testing.T, ctx context.Context, pool *pgxpool.Pool) (attemptID, setID, mistakeID, uid uuid.UUID) {
	t.Helper()
	uid = uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "7"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	mistakeID = uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"原题"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_sets (user_id, source, status, total_count) VALUES ($1, 'MANUAL', 'IN_PROGRESS', 1) RETURNING id`,
		uid).Scan(&setID); err != nil {
		t.Fatalf("insert set: %v", err)
	}
	var taskID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO generation_tasks (user_id, mistake_id, gen_type, count, practice_set_id) VALUES ($1, $2, 'VARIANT', 1, $3) RETURNING id`,
		uid, mistakeID, setID).Scan(&taskID); err != nil {
		t.Fatalf("insert task: %v", err)
	}
	var problemID uuid.UUID
	// 长文本答案 → 主观题（grading.IsObjective=false），SubmitAnswers 会留 is_correct NULL
	if err := pool.QueryRow(ctx,
		`INSERT INTO generated_problems (task_id, user_id, mistake_id, content, confidence_score, verify_method, subject_id)
		 VALUES ($1, $2, $3, '{"stem_text":"证明：等腰三角形两底角相等","answer":"由等腰三角形性质，作底边中线可证两底角相等","analysis":"作辅助线证明"}', 0.9, 'CROSS_MODEL', 1) RETURNING id`,
		taskID, uid, mistakeID).Scan(&problemID); err != nil {
		t.Fatalf("insert problem: %v", err)
	}
	var itemID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_items (set_id, problem_id, mistake_id, seq) VALUES ($1, $2, $3, 1) RETURNING id`,
		setID, problemID, mistakeID).Scan(&itemID); err != nil {
		t.Fatalf("insert item: %v", err)
	}
	attemptID = uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO practice_attempts (id, item_id, problem_id, user_id, user_answer) VALUES ($1, $2, $3, $4, '两底角相等，因为等边对等角')`,
		attemptID, itemID, problemID, uid); err != nil {
		t.Fatalf("insert attempt: %v", err)
	}
	return attemptID, setID, mistakeID, uid
}

func TestGraderEndToEnd(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	attemptID, setID, mistakeID, uid := insertPendingAttempt(t, ctx, pool)

	llm := &fakeGraderLLM{content: `{"is_correct": true, "comment": "  答案等价\n"}`}
	g := newTestGrader(pool, llm)

	// 经真实查询取待判行（同时验证 ListPendingAttempts 的 join 与 NULL 过滤）
	rows, err := g.gradeBatch(ctx)
	if err != nil {
		t.Fatalf("gradeBatch: %v", err)
	}
	var row = findRow(rows, attemptID)
	if row == nil {
		t.Fatal("待判作答未出现在 ListPendingAttempts 结果中")
	}
	stale := *row // 留存判分前的行，供幂等性验证
	if err := g.gradeOne(ctx, *row); err != nil {
		t.Fatalf("gradeOne: %v", err)
	}
	if llm.taskType != "grade_answer" {
		t.Fatalf("任务类型应为 grade_answer, got %q", llm.taskType)
	}

	// ① 回写：is_correct + graded_by + grading_comment
	var isCorrect bool
	var gradedBy, comment string
	if err := pool.QueryRow(ctx,
		`SELECT is_correct, graded_by, grading_comment FROM practice_attempts WHERE id = $1`, attemptID,
	).Scan(&isCorrect, &gradedBy, &comment); err != nil {
		t.Fatal(err)
	}
	if !isCorrect || gradedBy != "LLM" || comment != "答案等价" {
		t.Fatalf("回写错误: is_correct=%v graded_by=%q comment=%q", isCorrect, gradedBy, comment)
	}

	// ② practice.graded 事件落 outbox，载荷与客观题路径同构
	var payload []byte
	if err := pool.QueryRow(ctx,
		`SELECT payload FROM outbox_events WHERE event_type = 'practice.graded' AND payload->>'attempt_id' = $1`,
		attemptID.String()).Scan(&payload); err != nil {
		t.Fatalf("practice.graded 事件缺失: %v", err)
	}
	var p struct {
		UserID    string `json:"user_id"`
		MistakeID string `json:"mistake_id"`
		IsCorrect bool   `json:"is_correct"`
	}
	if err := json.Unmarshal(payload, &p); err != nil {
		t.Fatalf("decode payload: %v", err)
	}
	if p.UserID != uid.String() || p.MistakeID != mistakeID.String() || !p.IsCorrect {
		t.Fatalf("载荷错误: %+v", p)
	}

	// ③ 套卷完结：无待判作答 → FINISHED + 算分（1/1 = 100）
	var status string
	var score float64
	if err := pool.QueryRow(ctx,
		`SELECT status, score FROM practice_sets WHERE id = $1`, setID,
	).Scan(&status, &score); err != nil {
		t.Fatal(err)
	}
	if status != "FINISHED" || score != 100 {
		t.Fatalf("套卷应 FINISHED 且 100 分: status=%s score=%v", status, score)
	}

	// ④ 重复判分不重复发事件（条件回写 0 行 → 跳过）
	rows, err = g.gradeBatch(ctx)
	if err != nil {
		t.Fatalf("gradeBatch: %v", err)
	}
	if findRow(rows, attemptID) != nil {
		t.Fatal("已判作答不应再出现在待判列表")
	}
	llm.content = `{"is_correct": false, "comment": "另一判分，不应覆盖"}`
	if err := g.gradeOne(ctx, stale); err != nil {
		t.Fatalf("重复 gradeOne 应幂等成功: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`SELECT is_correct, graded_by, grading_comment FROM practice_attempts WHERE id = $1`, attemptID,
	).Scan(&isCorrect, &gradedBy, &comment); err != nil {
		t.Fatal(err)
	}
	if !isCorrect || gradedBy != "LLM" || comment != "答案等价" {
		t.Fatalf("重复判分覆盖首个结果或简评: correct=%v by=%q comment=%q", isCorrect, gradedBy, comment)
	}
	var eventCount int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_type = 'practice.graded' AND payload->>'attempt_id' = $1`,
		attemptID.String()).Scan(&eventCount); err != nil {
		t.Fatal(err)
	}
	if eventCount != 1 {
		t.Fatalf("事件应只发一次, got %d", eventCount)
	}
}

func TestGraderBlankCommentCompatibility(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	for _, response := range []string{
		`{"is_correct": false}`,
		`{"is_correct": false, "comment": ""}`,
		`{"is_correct": false, "comment": " \n\t "}`,
	} {
		t.Run(response, func(t *testing.T) {
			attemptID, _, _, _ := insertPendingAttempt(t, ctx, pool)
			g := newTestGrader(pool, &fakeGraderLLM{content: response})
			rows, err := g.gradeBatch(ctx)
			if err != nil {
				t.Fatal(err)
			}
			row := findRow(rows, attemptID)
			if row == nil {
				t.Fatal("pending attempt missing")
			}
			if err := g.gradeOne(ctx, *row); err != nil {
				t.Fatal(err)
			}
			var correct bool
			var comment pgtype.Text
			if err := pool.QueryRow(ctx, `SELECT is_correct, grading_comment FROM practice_attempts WHERE id=$1`, attemptID).
				Scan(&correct, &comment); err != nil {
				t.Fatal(err)
			}
			if correct || comment.Valid {
				t.Fatalf("blank comment must remain NULL with a valid false grade: correct=%v comment=%+v", correct, comment)
			}
		})
	}
}

func TestGraderLLMFailureKeepsPending(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	t.Cleanup(func() { pool.Close() }) // 先注册后执行：保证删除清理跑在关池之前

	attemptID, setID, _, _ := insertPendingAttempt(t, ctx, pool)
	// 本测试故意留下待判作答，测完清除，避免成为后续运行的历史遗留
	t.Cleanup(func() {
		if _, err := pool.Exec(context.Background(),
			`DELETE FROM practice_attempts WHERE id = $1`, attemptID); err != nil {
			t.Logf("cleanup attempt: %v", err)
		}
	})

	// LLM 返回无法解析的内容 → gradeOne 报错；markFailed 计数 +1，未达阈值不死信
	g := newTestGrader(pool, &fakeGraderLLM{content: "模型拒绝回答"})
	rows, err := g.gradeBatch(ctx)
	if err != nil {
		t.Fatalf("gradeBatch: %v", err)
	}
	row := findRow(rows, attemptID)
	if row == nil {
		t.Fatal("待判作答未出现在列表中")
	}
	gradeErr := g.gradeOne(ctx, *row)
	if gradeErr == nil {
		t.Fatal("解析失败应返回错误")
	}
	if err := g.markFailed(ctx, *row, gradeErr); err != nil {
		t.Fatalf("markFailed: %v", err)
	}

	// 失败计数已持久化，未死信
	var retryCount int16
	var gradedBy *string
	if err := pool.QueryRow(ctx,
		`SELECT grade_retry_count, graded_by FROM practice_attempts WHERE id = $1`, attemptID,
	).Scan(&retryCount, &gradedBy); err != nil {
		t.Fatal(err)
	}
	if retryCount != 1 || gradedBy != nil {
		t.Fatalf("retry_count=%d graded_by=%v, want 1 / NULL", retryCount, gradedBy)
	}

	// 未死信：仍在待判队列，作答保持未判，套卷不完结
	rows2, err := g.gradeBatch(ctx)
	if err != nil {
		t.Fatalf("gradeBatch: %v", err)
	}
	if findRow(rows2, attemptID) == nil {
		t.Fatal("未达阈值的失败作答应留在判分队列")
	}
	var status string
	if err := pool.QueryRow(ctx, `SELECT status FROM practice_sets WHERE id = $1`, setID).Scan(&status); err != nil {
		t.Fatal(err)
	}
	if status != "IN_PROGRESS" {
		t.Fatalf("判分失败套卷应保持 IN_PROGRESS, got %s", status)
	}
	var pending int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM practice_attempts WHERE id = $1 AND is_correct IS NULL`, attemptID,
	).Scan(&pending); err != nil {
		t.Fatal(err)
	}
	if pending != 1 {
		t.Fatal("判分失败作答应保持待判")
	}
}

func TestGraderDeadLetterExit(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	t.Cleanup(func() { pool.Close() }) // 先注册后执行：保证删除清理跑在关池之前

	attemptID, setID, _, _ := insertPendingAttempt(t, ctx, pool)
	t.Cleanup(func() {
		if _, err := pool.Exec(context.Background(),
			`DELETE FROM practice_attempts WHERE id = $1`, attemptID); err != nil {
			t.Logf("cleanup attempt: %v", err)
		}
	})
	// 已失败 maxGradeRetries-1 次：再失败一次即达阈值
	if _, err := pool.Exec(ctx,
		`UPDATE practice_attempts SET grade_retry_count = $1 WHERE id = $2`,
		maxGradeRetries-1, attemptID); err != nil {
		t.Fatal(err)
	}
	// 同卷加一条已判分作答（客观题答对）：验证完结时死信不计入分数分母
	var item2ID uuid.UUID
	if err := pool.QueryRow(ctx,
		`INSERT INTO practice_items (set_id, problem_id, mistake_id, seq)
		 SELECT set_id, problem_id, mistake_id, 2 FROM practice_items
		 WHERE id = (SELECT item_id FROM practice_attempts WHERE id = $1) RETURNING id`,
		attemptID).Scan(&item2ID); err != nil {
		t.Fatalf("insert second item: %v", err)
	}
	if _, err := pool.Exec(ctx,
		`INSERT INTO practice_attempts (id, item_id, problem_id, user_id, user_answer, is_correct, graded_by)
		 SELECT $1, $2, problem_id, user_id, '42', true, 'AUTO' FROM practice_attempts WHERE id = $3`,
		uuid.New(), item2ID, attemptID); err != nil {
		t.Fatalf("insert graded attempt: %v", err)
	}

	// 第 maxGradeRetries 次失败 → 死信
	g := newTestGrader(pool, &fakeGraderLLM{content: "模型拒绝回答"})
	rows, err := g.gradeBatch(ctx)
	if err != nil {
		t.Fatalf("gradeBatch: %v", err)
	}
	row := findRow(rows, attemptID)
	if row == nil {
		t.Fatal("待判作答未出现在列表中")
	}
	gradeErr := g.gradeOne(ctx, *row)
	if gradeErr == nil {
		t.Fatal("解析失败应返回错误")
	}
	if err := g.markFailed(ctx, *row, gradeErr); err != nil {
		t.Fatalf("markFailed: %v", err)
	}

	// ① 死信标记：graded_by=REVIEW、计数达阈值、错误原因落库
	var retryCount int16
	var gradedBy, lastError string
	if err := pool.QueryRow(ctx,
		`SELECT grade_retry_count, graded_by, grade_last_error FROM practice_attempts WHERE id = $1`,
		attemptID).Scan(&retryCount, &gradedBy, &lastError); err != nil {
		t.Fatal(err)
	}
	if gradedBy != "REVIEW" || retryCount != maxGradeRetries || lastError == "" {
		t.Fatalf("死信标记错误: retry=%d graded_by=%q err=%q", retryCount, gradedBy, lastError)
	}

	// ② 死信出判分队列，进人工复核列表
	rows2, err := g.gradeBatch(ctx)
	if err != nil {
		t.Fatalf("gradeBatch: %v", err)
	}
	if findRow(rows2, attemptID) != nil {
		t.Fatal("死信作答不应再出现在判分队列")
	}
	dead, err := sqlcdb.New(pool).ListGradingDeadLetters(ctx, sqlcdb.ListGradingDeadLettersParams{Limit: 50, Offset: 0})
	if err != nil {
		t.Fatalf("ListGradingDeadLetters: %v", err)
	}
	var inDead bool
	for _, d := range dead {
		if d.ID == attemptID {
			inDead = true
		}
	}
	if !inDead {
		t.Fatal("死信作答未出现在人工复核列表")
	}

	// ③ 套卷完结：死信不阻塞，分数按已判分作答计（1/1 = 100，死信不计分母）
	var setStatus string
	var score float64
	if err := pool.QueryRow(ctx,
		`SELECT status, score FROM practice_sets WHERE id = $1`, setID,
	).Scan(&setStatus, &score); err != nil {
		t.Fatal(err)
	}
	if setStatus != "FINISHED" || score != 100 {
		t.Fatalf("套卷应 FINISHED 且 100 分: status=%s score=%v", setStatus, score)
	}

	// ④ 死信不发 practice.graded（未判定不回灌掌握度）
	var eventCount int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_type = 'practice.graded' AND payload->>'attempt_id' = $1`,
		attemptID.String()).Scan(&eventCount); err != nil {
		t.Fatal(err)
	}
	if eventCount != 0 {
		t.Fatalf("死信不应发 practice.graded, got %d", eventCount)
	}
}

// partialEnv 部分分判分链路：数学以外科目（语文）启用 partial_credit。
func gradePartial(t *testing.T, ctx context.Context, pool *pgxpool.Pool, response string) (attemptID, setID uuid.UUID, g *Grader, row sqlcdb.ListPendingAttemptsRow) {
	t.Helper()
	attemptID, setID, _, _ = insertPendingAttempt(t, ctx, pool)
	g = newTestGrader(pool, &fakeGraderLLM{content: response}).WithSubjectProvider(workerSubjectProfiles{name: "语文"})
	rows, err := g.gradeBatch(ctx)
	if err != nil {
		t.Fatal(err)
	}
	r := findRow(rows, attemptID)
	if r == nil {
		t.Fatal("pending attempt missing")
	}
	if err := g.gradeOne(ctx, *r); err != nil {
		t.Fatal(err)
	}
	return attemptID, setID, g, *r
}

func TestGraderPartialCredit(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()

	attemptID, setID, g, stale := gradePartial(t, ctx, pool,
		`{"score_ratio": 0.5, "is_correct": false, "rubric": [{"point":"论点","awarded":true,"reason":"明确"},{"point":"论据","awarded":false,"reason":"缺例证"}], "comment": "部分得分"}`)

	var correct bool
	var ratio float64
	var rubric []byte
	if err := pool.QueryRow(ctx, `SELECT is_correct, score_ratio, rubric FROM practice_attempts WHERE id=$1`, attemptID).
		Scan(&correct, &ratio, &rubric); err != nil {
		t.Fatal(err)
	}
	var points []map[string]any
	if err := json.Unmarshal(rubric, &points); err != nil || correct || ratio != 0.5 || len(points) != 2 {
		t.Fatalf("partial writeback: correct=%v ratio=%v rubric=%s err=%v", correct, ratio, rubric, err)
	}
	if g.llm.(*fakeGraderLLM).user == "" || !strings.Contains(g.llm.(*fakeGraderLLM).user, "STUDENT_ANSWER_BEGIN") {
		t.Fatal("answer must be delimited in prompt")
	}

	// 事件：is_correct=false（未满分）+ score_ratio；套卷成绩 = 加权得分率 50
	var evRatio float64
	var evCorrect bool
	if err := pool.QueryRow(ctx,
		`SELECT (payload->>'score_ratio')::float8, (payload->>'is_correct')::bool FROM outbox_events
		 WHERE event_type='practice.graded' AND payload->>'attempt_id'=$1`, attemptID.String()).Scan(&evRatio, &evCorrect); err != nil {
		t.Fatal(err)
	}
	if evRatio != 0.5 || evCorrect {
		t.Fatalf("event payload: ratio=%v correct=%v", evRatio, evCorrect)
	}
	var score float64
	if err := pool.QueryRow(ctx, `SELECT score FROM practice_sets WHERE id=$1`, setID).Scan(&score); err != nil || score != 50 {
		t.Fatalf("set score = %v, %v", score, err)
	}

	// 幂等：重复判分不覆盖、不重发事件
	g.llm.(*fakeGraderLLM).content = `{"score_ratio": 1, "rubric": [{"point":"x","awarded":true}]}`
	if err := g.gradeOne(ctx, stale); err != nil {
		t.Fatal(err)
	}
	var n int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM outbox_events WHERE event_type='practice.graded' AND payload->>'attempt_id'=$1`, attemptID.String()).Scan(&n); err != nil || n != 1 {
		t.Fatalf("events = %d, %v", n, err)
	}
	if err := pool.QueryRow(ctx, `SELECT score_ratio FROM practice_attempts WHERE id=$1`, attemptID).Scan(&ratio); err != nil || ratio != 0.5 {
		t.Fatalf("regrade overwrote: %v %v", ratio, err)
	}
}

func TestGraderPartialFallbackAndMath(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()

	// 畸形部分分（百分制）但带合法 is_correct → 二值降级，ratio/rubric 为 NULL
	attemptID, setID, _, _ := gradePartial(t, ctx, pool, `{"score_ratio": 85, "is_correct": true, "rubric": []}`)
	var correct bool
	var ratio pgtype.Float8
	var rubric []byte
	if err := pool.QueryRow(ctx, `SELECT is_correct, score_ratio, rubric FROM practice_attempts WHERE id=$1`, attemptID).Scan(&correct, &ratio, &rubric); err != nil {
		t.Fatal(err)
	}
	if !correct || ratio.Valid || rubric != nil {
		t.Fatalf("fallback: correct=%v ratio=%+v rubric=%s", correct, ratio, rubric)
	}
	var score float64
	if err := pool.QueryRow(ctx, `SELECT score FROM practice_sets WHERE id=$1`, setID).Scan(&score); err != nil || score != 100 {
		t.Fatalf("score=%v %v", score, err)
	}

	// 完全无法解析：报错保持待判（交给重试/死信）
	attempt2, _, _, _ := insertPendingAttempt(t, ctx, pool)
	g := newTestGrader(pool, &fakeGraderLLM{content: `{"score_ratio": 2000}`}).WithSubjectProvider(workerSubjectProfiles{name: "语文"})
	rows, _ := g.gradeBatch(ctx)
	if err := g.gradeOne(ctx, *findRow(rows, attempt2)); err == nil {
		t.Fatal("unparseable partial output must error")
	}

	// 数学（partial_credit=false）：忽略 score_ratio，仍走二值 prompt
	attempt3, _, _, _ := insertPendingAttempt(t, ctx, pool)
	llm := &fakeGraderLLM{content: `{"is_correct": false, "score_ratio": 0.9}`}
	g = newTestGrader(pool, llm)
	rows, _ = g.gradeBatch(ctx)
	if err := g.gradeOne(ctx, *findRow(rows, attempt3)); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(llm.user, "score_ratio") {
		t.Fatal("math must use binary prompt")
	}
	if err := pool.QueryRow(ctx, `SELECT score_ratio FROM practice_attempts WHERE id=$1`, attempt3).Scan(&ratio); err != nil || ratio.Valid {
		t.Fatalf("math ratio must stay NULL: %+v %v", ratio, err)
	}
}

// 死信重排队后部分分重判：已完结套卷成绩按加权得分率校正（保留 RescoreFinishedSet 行为）。
func TestGraderRequeueRescoresPartial(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	attemptID, setID, _, uid := insertPendingAttempt(t, ctx, pool)
	// 同套卷再加一条已判全对的客观作答；待判行置死信，套卷先按 1/1 完结
	var problemID, mistakeID uuid.UUID
	if err := pool.QueryRow(ctx, `SELECT p.id, p.mistake_id FROM practice_attempts a JOIN generated_problems p ON p.id=a.problem_id WHERE a.id=$1`, attemptID).Scan(&problemID, &mistakeID); err != nil {
		t.Fatal(err)
	}
	var item2 uuid.UUID
	if err := pool.QueryRow(ctx, `INSERT INTO practice_items (set_id, problem_id, mistake_id, seq) VALUES ($1,$2,$3,2) RETURNING id`, setID, problemID, mistakeID).Scan(&item2); err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{
		`INSERT INTO practice_attempts (id, item_id, problem_id, user_id, user_answer, is_correct, graded_by) VALUES (gen_random_uuid(), '` + item2.String() + `', '` + problemID.String() + `', '` + uid.String() + `', 'a', true, 'AUTO')`,
		`UPDATE practice_attempts SET graded_by='REVIEW', grade_retry_count=3 WHERE id='` + attemptID.String() + `'`,
		`UPDATE practice_sets SET status='FINISHED', score=100, finished_at=now() WHERE id='` + setID.String() + `'`,
	} {
		if _, err := pool.Exec(ctx, q); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
	}
	if n, err := sqlcdb.New(pool).RequeueDeadLetterAttempt(ctx, attemptID); err != nil || n != 1 {
		t.Fatalf("requeue: %d %v", n, err)
	}
	g := newTestGrader(pool, &fakeGraderLLM{content: `{"score_ratio": 0.5, "rubric": [{"point":"p","awarded":false}]}`}).
		WithSubjectProvider(workerSubjectProfiles{name: "物理"})
	rows, _ := g.gradeBatch(ctx)
	if err := g.gradeOne(ctx, *findRow(rows, attemptID)); err != nil {
		t.Fatal(err)
	}
	var score float64
	if err := pool.QueryRow(ctx, `SELECT score FROM practice_sets WHERE id=$1`, setID).Scan(&score); err != nil || score != 75 {
		t.Fatalf("rescored set = %v, %v (want 75)", score, err)
	}
}
