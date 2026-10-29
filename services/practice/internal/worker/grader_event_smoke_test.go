package worker

// Kafka 事件触发冒烟（SMOKE_DATABASE_URL + SMOKE_KAFKA_BROKERS 启用，默认跳过）：
// 起真实判分 grader（注入真实 Consumer，uuid group；fake LLM 判分），
// 先就位再发布 grading.requested，断言主观题作答在远小于 30s 轮询周期内
// 被判分回写并完结套卷 —— 事件驱动为实时路径，轮询仅是兜底。

import (
	"context"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
)

func TestGraderTriggeredByGradingRequested(t *testing.T) {
	dsn := smokeDSN(t)
	brokers := smokeBrokers(t)
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	// 主观题待判作答（is_correct IS NULL）
	attemptID, setID, _, uid := insertPendingAttempt(t, ctx, pool)

	llm := &fakeGraderLLM{content: `{"is_correct": true, "comment": "答案等价"}`}
	g := newTestGrader(pool, llm)

	pub, con, err := eventbus.NewKafka(brokers, "smoke-practice-grader-"+uuid.NewString()[:8])
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	defer pub.Close()
	if err := eventbus.EnsureTopics(ctx, brokers, eventbus.TopicGradingRequested); err != nil {
		t.Fatalf("ensure topic: %v", err)
	}

	// 先起 grader（Subscribe 从 LastOffset 起，必须先就位再发事件）
	g.WithConsumer(con)
	go g.Run(ctx)
	time.Sleep(3 * time.Second) // 等 consumer group join

	// 发布 grading.requested（循环重发兜底：信号重复无害，条件回写已防重复判分）
	done := make(chan struct{})
	defer close(done)
	go publishUntil(ctx, pub, eventbus.TopicGradingRequested, uid.String(), done)

	// 轮询周期 30s：20s 内作答被判 + 套卷完结 ⇒ 只能来自事件触发
	deadline := time.Now().Add(20 * time.Second)
	for {
		var isCorrect *bool
		var gradedBy *string
		if err := pool.QueryRow(ctx,
			`SELECT is_correct, graded_by FROM practice_attempts WHERE id = $1`, attemptID,
		).Scan(&isCorrect, &gradedBy); err != nil {
			t.Fatal(err)
		}
		var setStatus string
		if err := pool.QueryRow(ctx,
			`SELECT status FROM practice_sets WHERE id = $1`, setID).Scan(&setStatus); err != nil {
			t.Fatal(err)
		}
		if isCorrect != nil && *isCorrect && gradedBy != nil && *gradedBy == "LLM" && setStatus == "FINISHED" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("20s 内未判分（轮询周期 30s，说明事件未触发）: is_correct=%v graded_by=%v set=%s",
				isCorrect, gradedBy, setStatus)
		}
		time.Sleep(300 * time.Millisecond)
	}
	t.Log("事件触发判分完成: attempt graded by LLM, set FINISHED")
}
