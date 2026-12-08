// 主观题判分 worker（ARCHITECTURE.md §9.4）：
// 轮询待判作答（is_correct IS NULL 且未死信）→ grade_answer 任务经 llm-gateway 判分
// → 同事务回写 + 发 practice.graded（回灌掌握度）→ 全部判完则完结套卷。
// 持久故障出口：失败计数 DB 持久化（grade_retry_count，多实例/重启安全），
// 达 maxGradeRetries 转死信（graded_by='REVIEW'），不再阻塞套卷完结，人工复核走 runbook。
package worker

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"strings"
	"sync/atomic"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/pkg/subjectprofile"
	"github.com/phantommatthew/mathematics/services/practice/internal/grading"
	"github.com/phantommatthew/mathematics/services/practice/internal/pipeline"
	"github.com/phantommatthew/mathematics/services/practice/internal/prompts"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

// gradeBatchSize 每轮捞取的待判作答上限。
const gradeBatchSize = 8

// maxGradeRetries 判分失败上限，达到后转死信（ graded_by='REVIEW' ）。
// 死信作答由人工复核裁定（graded_by='MANUAL'）或修复故障后重置重排队（runbook 见 §9.4）。
const maxGradeRetries int16 = 3

// reconcileInterval 未完结套卷巡检的最小间隔。按套卷加锁后并发判分不再产生滞留，
// 巡检只兜底存量与异常数据，不必随每次判分触发。
const reconcileInterval = 5 * time.Minute

type Grader struct {
	pool     *pgxpool.Pool
	llm      pipeline.LLMClient
	interval time.Duration
	// batchSize 每轮捞取上限（字段化供测试放大，脏库下历史遗留不会挤掉目标行）
	batchSize int32
	consumer  eventbus.Consumer // nil = 纯轮询（未配置 Kafka 的部署）
	subjects  subjectprofile.Provider
	// lastReconcile 上次巡检时刻（UnixNano）；tick 会被轮询与事件两个 goroutine 并发调用。
	lastReconcile atomic.Int64
}

func (g *Grader) WithSubjectProvider(provider subjectprofile.Provider) *Grader {
	g.subjects = provider
	return g
}

func NewGrader(pool *pgxpool.Pool, llm pipeline.LLMClient) *Grader {
	return &Grader{pool: pool, llm: llm, interval: 30 * time.Second, batchSize: gradeBatchSize}
}

// WithConsumer 注入事件消费者（main 经 eventbus.NewConsumerFromEnv 构造；注入后走事件驱动）。
func (g *Grader) WithConsumer(c eventbus.Consumer) *Grader {
	g.consumer = c
	return g
}

// Run 阻塞运行判分循环。事件驱动为实时路径：grading.requested 到达即跑一次 tick
// （事件幂等无害——条件回写 GradeAttemptIfPending 已防重复判分/重复发事件）；
// 30s 轮询降级为兜底。
func (g *Grader) Run(ctx context.Context) {
	if g.consumer != nil {
		go func() {
			err := g.consumer.Subscribe(ctx, eventbus.TopicGradingRequested,
				func(hctx context.Context, _ eventbus.Event) error {
					g.tick(hctx)
					return nil // 触发信号无需重投：tick 失败由兜底轮询补上
				})
			if err != nil && ctx.Err() == nil {
				log.Printf("subscribe %s: %v", eventbus.TopicGradingRequested, err)
			}
		}()
	}
	ticker := time.NewTicker(g.interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			g.tick(ctx)
		}
	}
}

func (g *Grader) tick(ctx context.Context) {
	g.backfillManual(ctx)
	if last, now := g.lastReconcile.Load(), time.Now().UnixNano(); now-last >= int64(reconcileInterval) &&
		g.lastReconcile.CompareAndSwap(last, now) {
		g.reconcileSets(ctx)
	}

	rows, err := g.gradeBatch(ctx)
	if err != nil {
		log.Printf("grader list pending: %v", err)
		return
	}
	for _, row := range rows {
		if err := g.gradeOne(ctx, row); err != nil {
			log.Printf("grade attempt %s: %v", row.ID, err)
			if merr := g.markFailed(ctx, row, err); merr != nil {
				log.Printf("mark attempt %s failed: %v", row.ID, merr)
			}
		}
	}
}

// backfillManual 死信人工裁定（graded_by='MANUAL'，runbook §9.4）后的掌握度补回灌：
// 补发 practice.graded（与判分回写同构），MarkManualBackfilled 条件置位防重发。
func (g *Grader) backfillManual(ctx context.Context) {
	rows, err := sqlcdb.New(g.pool).ListManualBackfillPending(ctx, gradeBatchSize)
	if err != nil {
		log.Printf("grader list backfill: %v", err)
		return
	}
	for _, row := range rows {
		tx, err := g.pool.Begin(ctx)
		if err != nil {
			log.Printf("backfill begin tx: %v", err)
			return
		}
		n, err := sqlcdb.New(tx).MarkManualBackfilled(ctx, row.ID)
		if err == nil && n > 0 && row.SourceMistakeID.Valid {
			var e eventbus.Event
			e, err = eventbus.NewEvent(eventbus.TopicPracticeGraded, gradedPayload{
				UserID: row.UserID, MistakeID: row.SourceMistakeID.Bytes,
				IsCorrect: row.IsCorrect.Bool, AttemptID: row.ID,
			})
			if err == nil {
				err = (outbox.Publisher{}).PublishTx(ctx, tx, eventbus.TopicPracticeGraded, row.UserID.String(), e)
			}
		}
		if err != nil {
			tx.Rollback(ctx)
			log.Printf("backfill attempt %s: %v", row.ID, err)
			continue
		}
		if err := tx.Commit(ctx); err != nil {
			log.Printf("backfill commit %s: %v", row.ID, err)
			continue
		}
		log.Printf("attempt %s 人工裁定已补回灌（correct=%v）", row.ID, row.IsCorrect.Bool)
	}
}

// gradeBatch 取一批待判作答（is_correct IS NULL 且未死信）。
func (g *Grader) gradeBatch(ctx context.Context) ([]sqlcdb.ListPendingAttemptsRow, error) {
	return sqlcdb.New(g.pool).ListPendingAttempts(ctx, g.batchSize)
}

// gradedPayload practice.graded 事件载荷（§5.2），与 server.SubmitAnswers 客观题路径同构：
// review-svc 按 mistake_id 回灌掌握度（§8.4），key 用 user_id 保证同用户分区有序。
type gradedPayload struct {
	UserID    uuid.UUID `json:"user_id"`
	MistakeID uuid.UUID `json:"mistake_id"`
	IsCorrect bool      `json:"is_correct"` // 满分才为 true（旧消费者按此回灌）
	// ScoreRatio 仅部分分判分携带；review-svc 据此按 PARTIAL_CORRECT_THRESHOLD 判过关。
	ScoreRatio *float64  `json:"score_ratio,omitempty"`
	AttemptID  uuid.UUID `json:"attempt_id"`
}

// gradeOutcome 一次 LLM 判分的落库结果；scoreRatio==nil 表示二值判分。
type gradeOutcome struct {
	isCorrect   bool
	scoreRatio  *float64
	rubricJSON  []byte
	comment     string
	provisional bool
}

// grade 调 LLM 判分。科目启用部分分时先要结构化得分点；输出畸形（解析/校验失败）
// 降级为二值判分——同一响应若带合法 is_correct 则据此落库，否则返回错误走失败重试/死信。
func (g *Grader) grade(ctx context.Context, profile subjectprofile.Profile, stem, stdAnswer, analysis, userAnswer string) (gradeOutcome, error) {
	if profile.PartialCredit {
		sys, user := prompts.BuildPartialGradeMessages(profile, stem, stdAnswer, analysis, userAnswer)
		raw, _, err := g.llm.Chat(ctx, "grade_answer", "", sys, user, prompts.PartialGradeSchema)
		if err != nil {
			return gradeOutcome{}, err
		}
		pr, perr := prompts.ParsePartialGradeResult(raw)
		if perr == nil {
			rubric, err := json.Marshal(pr.Rubric)
			if err != nil {
				return gradeOutcome{}, err
			}
			ratio := pr.ScoreRatio
			return gradeOutcome{isCorrect: pr.IsCorrect(), scoreRatio: &ratio, rubricJSON: rubric, comment: pr.Comment}, nil
		}
		br, berr := prompts.ParseGradeResult(raw)
		if berr != nil {
			return gradeOutcome{}, fmt.Errorf("partial grade malformed (%v) and no binary fallback: %w", perr, berr)
		}
		log.Printf("partial grade malformed, fallback to binary grading: %v", perr)
		return gradeOutcome{isCorrect: br.IsCorrect, comment: strings.TrimSpace(br.Comment)}, nil
	}
	sys, user := prompts.BuildGradeMessages(profile, stem, stdAnswer, analysis, userAnswer)
	raw, _, err := g.llm.Chat(ctx, "grade_answer", "", sys, user, prompts.GradeSchema)
	if err != nil {
		return gradeOutcome{}, err
	}
	res, err := prompts.ParseGradeResult(raw)
	if err != nil {
		return gradeOutcome{}, err
	}
	return gradeOutcome{isCorrect: res.IsCorrect, comment: strings.TrimSpace(res.Comment)}, nil
}

func derefFloat(p *float64) float64 {
	if p == nil {
		return 0
	}
	return *p
}

// gradeOne 判一条作答：LLM 判分（库外调用）→ 单事务完成回写/发事件/完结判定。
func (g *Grader) gradeOne(ctx context.Context, row sqlcdb.ListPendingAttemptsRow) error {
	if g.subjects == nil || !row.SubjectID.Valid {
		return fmt.Errorf("subject metadata unavailable for attempt %s", row.ID)
	}
	profile, err := g.subjects.GetSubjectProfile(ctx, row.UserID, row.SubjectID.Int16)
	if err != nil {
		return fmt.Errorf("load grading subject: %w", err)
	}
	if profile.ID != row.SubjectID.Int16 || profile.Name == "" {
		return fmt.Errorf("invalid grading subject profile")
	}
	var c map[string]any
	_ = json.Unmarshal(row.Content, &c)
	var out gradeOutcome
	gradedBy := "LLM"
	if correct, automatic := grading.Objective(profile, c, row.UserAnswer.String); automatic {
		out.isCorrect = correct
		gradedBy = "AUTO"
	} else if row.VerifyMethod.String == "BANK" {
		profile = subjectprofile.ResolveForCompetition(profile)
		out, err = g.gradeBank(ctx, profile, c, row.UserAnswer.String)
	} else {
		out, err = g.grade(ctx, profile, questionText(c), strOf(c, "answer"), strOf(c, "analysis"), row.UserAnswer.String)
	}
	if err != nil {
		return err
	}
	comment := out.comment
	log.Printf("attempt %s graded: correct=%v partial=%v", row.ID, out.isCorrect, out.scoreRatio != nil)

	tx, err := g.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)

	if _, err := q.GetPracticeSetForUpdate(ctx, sqlcdb.GetPracticeSetForUpdateParams{ID: row.SetID, UserID: row.UserID}); err != nil {
		return err
	}
	// 条件回写：0 行 = 已被其他实例判过，跳过（防重复发事件导致掌握度重复回灌）
	n, err := q.GradeAttemptIfPending(ctx, sqlcdb.GradeAttemptIfPendingParams{
		ID:             row.ID,
		IsCorrect:      pgtype.Bool{Bool: out.isCorrect, Valid: true},
		GradedBy:       pgtype.Text{String: gradedBy, Valid: true},
		GradingComment: pgtype.Text{String: comment, Valid: comment != ""},
		ScoreRatio:     pgtype.Float8{Float64: derefFloat(out.scoreRatio), Valid: out.scoreRatio != nil},
		Rubric:         out.rubricJSON,
		Provisional:    out.provisional,
	})
	if err != nil {
		return err
	}
	if n == 0 {
		return nil
	}

	if row.SourceMistakeID.Valid {
		e, err := eventbus.NewEvent(eventbus.TopicPracticeGraded, gradedPayload{
			UserID: row.UserID, MistakeID: row.SourceMistakeID.Bytes,
			IsCorrect: out.isCorrect, ScoreRatio: out.scoreRatio, AttemptID: row.ID,
		})
		if err != nil {
			return err
		}
		if err := (outbox.Publisher{}).PublishTx(ctx, tx, eventbus.TopicPracticeGraded, row.UserID.String(), e); err != nil {
			return err
		}
	}

	if err := finishSetIfDrained(ctx, q, row.SetID, row.UserID); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// markFailed 判分失败计数 +1（DB 持久化）；达阈值转死信后这条作答即出判分队列，
// 可能是套卷最后一条活作答，需同事务检查完结。
// 并发注记：两实例同时判同一条失败会各计一次（计数跳 2），有界可接受。
func (g *Grader) markFailed(ctx context.Context, row sqlcdb.ListPendingAttemptsRow, cause error) error {
	tx, err := g.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)
	q := sqlcdb.New(tx)

	if _, err := q.GetPracticeSetForUpdate(ctx, sqlcdb.GetPracticeSetForUpdateParams{ID: row.SetID, UserID: row.UserID}); err != nil {
		return err
	}
	res, err := q.MarkAttemptGradeFailed(ctx, sqlcdb.MarkAttemptGradeFailedParams{
		ID:              row.ID,
		GradeLastError:  pgtype.Text{String: truncate(cause.Error(), 500), Valid: true},
		GradeRetryCount: maxGradeRetries,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		// is_correct IS NULL 守卫未命中：列取后已被其他实例判分成功，无需记失败
		return nil
	}
	if err != nil {
		return err
	}
	if res.GradedBy.String == "REVIEW" {
		log.Printf("attempt %s 判分死信（%d 次失败），转人工复核；最近错误: %v",
			row.ID, res.GradeRetryCount, cause)
		if err := finishSetIfDrained(ctx, q, row.SetID, row.UserID); err != nil {
			return err
		}
	}
	return tx.Commit(ctx)
}

// finishSetIfDrained 套卷无活待判作答时完结：分数按已判分作答计（死信不计分母）；
// 极端情况全灭（无任何已判作答）则分数留 NULL 照常完结，不再阻塞用户。
func finishSetIfDrained(ctx context.Context, q *sqlcdb.Queries, setID, userID uuid.UUID) error {
	unanswered, err := q.CountSetUnansweredItems(ctx, setID)
	if err != nil || unanswered > 0 {
		return err
	}
	pending, err := q.CountSetPendingAttempts(ctx, setID)
	if err != nil {
		return err
	}
	if pending > 0 {
		return nil
	}
	counts, err := q.CountSetAttemptsGraded(ctx, sqlcdb.CountSetAttemptsGradedParams{
		SetID: setID, UserID: userID,
	})
	if err != nil {
		return err
	}
	var score pgtype.Float4
	denom := counts.Weight
	if denom <= 0 && counts.Graded > 0 {
		denom = float64(counts.Graded)
	}
	if denom > 0 {
		score = pgtype.Float4{Float32: float32(counts.Earned / denom * 100), Valid: true}
	}
	if err := q.FinishPracticeSet(ctx, sqlcdb.FinishPracticeSetParams{ID: setID, Score: score}); err != nil {
		return err
	}
	// 套卷已完结后才重判的死信（ops 重排队）：成绩随之校正，其余情形为无变化的空操作
	return q.RescoreFinishedSet(ctx, sqlcdb.RescoreFinishedSetParams{ID: setID, Score: score})
}

func (g *Grader) reconcileSets(ctx context.Context) {
	sets, err := sqlcdb.New(g.pool).ListDrainedPracticeSets(ctx, gradeBatchSize)
	if err != nil {
		log.Printf("grader list drained sets: %v", err)
		return
	}
	for _, set := range sets {
		err := func() error {
			tx, err := g.pool.Begin(ctx)
			if err != nil {
				return err
			}
			defer tx.Rollback(ctx)
			q := sqlcdb.New(tx)
			locked, err := q.GetPracticeSetForUpdate(ctx, sqlcdb.GetPracticeSetForUpdateParams{ID: set.ID, UserID: set.UserID})
			if err != nil {
				return err
			}
			if locked.Status != sqlcdb.PracticeStatusREADY && locked.Status != sqlcdb.PracticeStatusINPROGRESS {
				return nil
			}
			if err := finishSetIfDrained(ctx, q, set.ID, set.UserID); err != nil {
				return err
			}
			return tx.Commit(ctx)
		}()
		if err != nil {
			log.Printf("grader reconcile set %s: %v", set.ID, err)
		}
	}
}

func truncate(s string, max int) string {
	if len(s) <= max {
		return s
	}
	return s[:max]
}

func (g *Grader) gradeBank(ctx context.Context, profile subjectprofile.Profile, content map[string]any, userAnswer string) (gradeOutcome, error) {
	answerType := strOf(content, "answer_type")
	provisional := answerType == "proof"
	rubric := rubricItems(content["rubric"])
	stem := questionText(content)
	if len(rubric) == 0 {
		out, err := g.grade(ctx, profile, stem, strOf(content, "answer"), strOf(content, "analysis"), userAnswer)
		if err != nil {
			return gradeOutcome{}, err
		}
		out.provisional = provisional
		return out, nil
	}
	sys, user := prompts.BuildRubricGradeMessages(profile, stem, "", strOf(content, "answer"), strOf(content, "analysis"), rubric, userAnswer)
	raw, _, err := g.llm.Chat(ctx, "grade_answer", "", sys, user, prompts.RubricGradeSchema)
	if err != nil {
		return gradeOutcome{}, err
	}
	parsed, err := prompts.ParseRubricGradeResult(raw, len(rubric))
	if err != nil {
		return gradeOutcome{}, err
	}
	var awarded, total float64
	points := make([]map[string]any, len(rubric))
	for i, item := range rubric {
		total += item.Score
		if parsed.Awarded[i] {
			awarded += item.Score
		}
		points[i] = map[string]any{"point": item.Point, "awarded": parsed.Awarded[i]}
	}
	ratio := 0.0
	if total > 0 {
		ratio = awarded / total
	}
	encoded, err := json.Marshal(points)
	if err != nil {
		return gradeOutcome{}, err
	}
	return gradeOutcome{
		isCorrect: ratio >= 0.999, scoreRatio: &ratio, rubricJSON: encoded,
		comment: parsed.Comment, provisional: provisional,
	}, nil
}

func rubricItems(raw any) []prompts.RubricItem {
	list, ok := raw.([]any)
	if !ok {
		return nil
	}
	out := make([]prompts.RubricItem, 0, len(list))
	for _, item := range list {
		fields, ok := item.(map[string]any)
		if !ok {
			return nil
		}
		score, _ := fields["score"].(float64)
		point := strOf(fields, "point")
		if point == "" || score < 0 {
			return nil
		}
		out = append(out, prompts.RubricItem{Point: point, Score: score})
	}
	return out
}

func strOf(m map[string]any, key string) string {
	if v, ok := m[key].(string); ok {
		return v
	}
	return ""
}

func questionText(content map[string]any) string {
	var parts []string
	for _, key := range []string{"stem_text", "stem_latex", "part_prompt_text", "part_prompt_latex"} {
		if text := strOf(content, key); strings.TrimSpace(text) != "" {
			parts = append(parts, text)
		}
	}
	if blocks, ok := content["code_blocks"].([]any); ok {
		for _, raw := range blocks {
			if block, ok := raw.(map[string]any); ok {
				parts = append(parts, strOf(block, "caption"), strOf(block, "language"), strOf(block, "source"))
			}
		}
	}
	return strings.TrimSpace(strings.Join(parts, "\n"))
}
