package worker

// Kafka 事件触发冒烟（SMOKE_DATABASE_URL + SMOKE_KAFKA_BROKERS 启用，默认跳过）：
// 起真实生成 worker（注入真实 Consumer，group 用 uuid 防 offset 互相干扰；
// pipeline 依赖用 fake LLM/loader），先就位再发布 generation.requested
// （Subscribe 从 LastOffset 起），断言任务在远小于 30s 轮询周期内被处理 ——
// 即事件驱动为实时路径，轮询仅是兜底。

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/practice/internal/pipeline"
	"github.com/phantommatthew/mathematics/services/practice/internal/prompts"
	"github.com/phantommatthew/mathematics/services/practice/internal/repo/sqlcdb"
)

func smokeBrokers(t *testing.T) []string {
	t.Helper()
	v := os.Getenv("SMOKE_KAFKA_BROKERS")
	if v == "" {
		t.Skip("SMOKE_KAFKA_BROKERS not set")
	}
	return strings.Split(v, ",")
}

// fakeGenLLM 生成管线用 fake LLM：generate_variant 返回固定变式，
// verify_answer 按题干匹配返回一致答案（交叉验证通过 → CROSS_MODEL 入库）。
// calls 计数用于直接观测「worker 被事件驱动跑了 pipeline」。
type fakeGenLLM struct {
	genResponse   string
	verifyAnswers map[string]string // stem → 验证方独立求解答案
	calls         atomic.Int32
}

func (f *fakeGenLLM) Chat(_ context.Context, taskType, _, _, user, _ string) (string, string, error) {
	f.calls.Add(1)
	if taskType == "generate_variant" {
		return f.genResponse, "deepseek", nil
	}
	for stem, ans := range f.verifyAnswers {
		if strings.Contains(user, stem) {
			return fmt.Sprintf(`{"answer": %q}`, ans), "qwen", nil
		}
	}
	return "", "", fmt.Errorf("no fake answer")
}

// fakeMistakeLoader 生成管线用 fake 错题源：内容固定（不依赖 mistake-svc）。
type fakeMistakeLoader struct{ content []byte }

func (f fakeMistakeLoader) GetContent(context.Context, uuid.UUID, uuid.UUID) (int16, []int64, []byte, error) {
	return 1, nil, f.content, nil
}

// publishUntil 后台每 500ms 重发一次触发事件（信号重复无害：tick 幂等），done 关闭后停止。
func publishUntil(ctx context.Context, pub *eventbus.KafkaPublisher, topic, key string, done <-chan struct{}) {
	e, err := eventbus.NewEvent(topic, map[string]string{"user_id": key})
	if err != nil {
		return
	}
	t := time.NewTicker(500 * time.Millisecond)
	defer t.Stop()
	for {
		_ = pub.Publish(ctx, topic, key, e)
		select {
		case <-done:
			return
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

func TestWorkerTriggeredByGenerationRequested(t *testing.T) {
	dsn := smokeDSN(t)
	brokers := smokeBrokers(t)
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	// 链路：user → mistake → set(GENERATING) → task(PENDING)
	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "9"+uid.String()[:10]); err != nil {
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
		`INSERT INTO practice_sets (user_id, source, total_count) VALUES ($1, 'MANUAL', 1) RETURNING id`,
		uid).Scan(&setID); err != nil {
		t.Fatalf("insert set: %v", err)
	}
	// 共享库有历史遗留 PENDING 任务；认领按 created_at, id 排序，
	// 固定最早创建时间保证本任务被首个 tick 认领。
	taskID := uuid.MustParse("00000000-0000-4000-8000-" + strings.ReplaceAll(uuid.NewString(), "-", "")[:12])
	if _, err := pool.Exec(ctx,
		`INSERT INTO generation_tasks (id, user_id, mistake_id, gen_type, count, template_id, template_ver, practice_set_id, created_at)
		 VALUES ($1, $2, $3, 'VARIANT', 1, 'math_variant', 1, $4, '2000-01-01T00:00:00Z')`,
		taskID, uid, mistakeID, setID); err != nil {
		t.Fatalf("insert task: %v", err)
	}

	// 真实 pipeline（真实 DB store）+ fake LLM/loader
	variant := prompts.Variant{Stem: "事件触发变式：解方程 x²-7x+12=0", Answer: "x=3 或 x=4", Solution: "因式分解 (x-3)(x-4)"}
	genResp, _ := json.Marshal(map[string]any{"variants": []prompts.Variant{variant}})
	llm := &fakeGenLLM{
		genResponse:   string(genResp),
		verifyAnswers: map[string]string{variant.Stem: "x=3 或 x=4"},
	}
	p := pipeline.New(sqlcdb.New(pool), llm,
		fakeMistakeLoader{content: []byte(`{"stem_text":"解方程 x²-5x+6=0","answer":"x=2 或 x=3","analysis":"因式分解"}`)}, nil).
		WithSubjectProvider(workerSubjectProfiles{})

	pub, con, err := eventbus.NewKafka(brokers, "smoke-practice-worker-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	defer pub.Close()
	if err := eventbus.EnsureTopics(ctx, brokers, eventbus.TopicGenerationRequested); err != nil {
		t.Fatalf("ensure topic: %v", err)
	}

	// 先起 worker（Subscribe 从 LastOffset 起，必须先就位再发事件）
	w := New(pool, p).WithConsumer(con)
	go w.Run(ctx)
	time.Sleep(3 * time.Second) // 等 consumer group join

	// 发布 generation.requested（循环重发兜底：信号重复无害，防 join 未完成丢首条）
	done := make(chan struct{})
	defer close(done)
	go publishUntil(ctx, pub, eventbus.TopicGenerationRequested, uid.String(), done)

	// 轮询周期 30s：20s 内任务 DONE 且套卷 READY ⇒ 只能来自事件触发
	deadline := time.Now().Add(20 * time.Second)
	for {
		var taskStatus, setStatus string
		var taskErr *string
		if err := pool.QueryRow(ctx,
			`SELECT status, error FROM generation_tasks WHERE id = $1`, taskID).Scan(&taskStatus, &taskErr); err != nil {
			t.Fatal(err)
		}
		if err := pool.QueryRow(ctx,
			`SELECT status FROM practice_sets WHERE id = $1`, setID).Scan(&setStatus); err != nil {
			t.Fatal(err)
		}
		if taskStatus == "DONE" && setStatus == "READY" {
			break
		}
		if taskStatus == "FAILED" {
			t.Fatalf("任务失败: %v", *taskErr)
		}
		if time.Now().After(deadline) {
			t.Fatalf("20s 内未处理（轮询周期 30s，说明事件未触发）: task=%s set=%s llm_calls=%d",
				taskStatus, setStatus, llm.calls.Load())
		}
		time.Sleep(300 * time.Millisecond)
	}
	if llm.calls.Load() == 0 {
		t.Fatal("fake LLM 未被调用，pipeline 未运行")
	}
	t.Logf("事件触发处理完成: task DONE, set READY, llm_calls=%d", llm.calls.Load())
}
