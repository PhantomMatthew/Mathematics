package worker_test

// 冒烟测试：真实 Postgres 上的 OCR 闭环（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：认领任务（SKIP LOCKED）→ Mock 识别 → 回写 fake mistake-svc（断言 x-user-id 转发）
// → 任务 DONE；以及失败路径：回队 PENDING / 重试耗尽 FAILED。

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/metadata"
	"google.golang.org/grpc/test/bufconn"

	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/services/ocr/internal/clients"
	"github.com/phantommatthew/mathematics/services/ocr/internal/provider"
	"github.com/phantommatthew/mathematics/services/ocr/internal/repo/sqlcdb"
	"github.com/phantommatthew/mathematics/services/ocr/internal/worker"
)

func smokeDSN(t *testing.T) string {
	t.Helper()
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	return dsn
}

// fakeMistakeServer 进程内 fake mistake-svc：只实现 ApplyOcrResult，记录收到的回写与身份。
type fakeMistakeServer struct {
	mistakev1.UnimplementedMistakeServiceServer
	mu      sync.Mutex
	calls   []*mistakev1.ApplyOcrResultRequest
	userIDs []string
	err     error // 非 nil 时模拟回写失败
}

func (f *fakeMistakeServer) ApplyOcrResult(ctx context.Context, req *mistakev1.ApplyOcrResultRequest) (*mistakev1.Mistake, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.err != nil {
		return nil, f.err
	}
	f.calls = append(f.calls, req)
	md, _ := metadata.FromIncomingContext(ctx)
	if v := md.Get("x-user-id"); len(v) > 0 {
		f.userIDs = append(f.userIDs, v[0])
	} else {
		f.userIDs = append(f.userIDs, "")
	}
	return &mistakev1.Mistake{Id: req.MistakeId}, nil
}

func (f *fakeMistakeServer) callCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.calls)
}

// callFor 按 mistake_id 找回写记录（共享队列下其他任务可能也被认领回写，总数断言不可靠）。
func (f *fakeMistakeServer) callFor(mistakeID string) *mistakev1.ApplyOcrResultRequest {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, c := range f.calls {
		if c.MistakeId == mistakeID {
			return c
		}
	}
	return nil
}

// tickUntil 反复 Tick 直到指定任务离开 PENDING（共享队列下可能先认领到他包遗留任务），
// 有界循环防止死等。
func tickUntil(t *testing.T, w *worker.Worker, pool *pgxpool.Pool, taskID int64) string {
	t.Helper()
	ctx := context.Background()
	for i := 0; i < 50; i++ {
		var status string
		if err := pool.QueryRow(ctx, `SELECT status FROM ocr_tasks WHERE id = $1`, taskID).Scan(&status); err != nil {
			t.Fatal(err)
		}
		if status != "PENDING" {
			return status
		}
		w.Tick(ctx)
	}
	t.Fatalf("任务 %d 始终未被处理", taskID)
	return ""
}

// newFakeWriter 起 bufconn fake mistake-svc，返回挂到其上的回写客户端。
func newFakeWriter(t *testing.T, fake *fakeMistakeServer) *clients.OcrResultWriter {
	t.Helper()
	lis := bufconn.Listen(1024 * 1024)
	gs := grpc.NewServer()
	mistakev1.RegisterMistakeServiceServer(gs, fake)
	go func() { _ = gs.Serve(lis) }()
	t.Cleanup(gs.Stop)

	conn, err := grpc.NewClient("passthrough:///bufnet",
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) {
			return lis.DialContext(ctx)
		}),
		grpc.WithTransportCredentials(insecure.NewCredentials()))
	if err != nil {
		t.Fatalf("dial bufconn: %v", err)
	}
	t.Cleanup(func() { conn.Close() })
	return clients.NewOcrResultWriterFromConn(conn, nil) // nil authMgr → 开发模式回退 x-user-id
}

// seedTask 造 user + subject + mistake + ocr_task，返回任务属主与 mistake ID。
func seedTask(t *testing.T, pool *pgxpool.Pool) (uid, mistakeID uuid.UUID, taskID int64) {
	t.Helper()
	ctx := context.Background()
	uid = uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "3"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO subjects (id, name) VALUES (1, '数学') ON CONFLICT DO NOTHING`); err != nil {
		t.Fatal(err)
	}
	mistakeID = uuid.New()
	if _, err := pool.Exec(ctx,
		`INSERT INTO mistakes (id, user_id, subject_id, content) VALUES ($1, $2, 1, '{"stem_text":"待识别"}')`,
		mistakeID, uid); err != nil {
		t.Fatalf("insert mistake: %v", err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO ocr_tasks (mistake_id, user_id, image_url) VALUES ($1, $2, $3) RETURNING id`,
		mistakeID, uid, "https://oss.example.com/img/"+mistakeID.String()+".jpg").Scan(&taskID); err != nil {
		t.Fatalf("insert ocr_task: %v", err)
	}
	return uid, mistakeID, taskID
}

func TestClaimRecoveryAndFencingSmoke(t *testing.T) {
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, smokeDSN(t))
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	_, _, id := seedTask(t, pool)
	q := sqlcdb.New(pool)
	old, err := q.ClaimOcrTask(ctx)
	if err != nil || old.ID != id {
		t.Fatalf("claim: id=%d err=%v", old.ID, err)
	}
	if err := q.RecoverOcrTasks(ctx); err != nil {
		t.Fatal(err)
	}
	var freshStatus string
	var freshToken pgtype.UUID
	err = pool.QueryRow(ctx, `SELECT status,claim_token FROM ocr_tasks WHERE id=$1`, id).Scan(&freshStatus, &freshToken)
	if err != nil || freshStatus != "PROCESSING" || freshToken != old.ClaimToken {
		t.Fatalf("unexpired lease was recovered: %s, %v", freshStatus, err)
	}
	if _, err := pool.Exec(ctx, `UPDATE ocr_tasks SET claimed_at=now()-interval '11 minutes' WHERE id=$1`, id); err != nil {
		t.Fatal(err)
	}
	if err := q.RecoverOcrTasks(ctx); err != nil {
		t.Fatal(err)
	}
	current, err := q.ClaimOcrTask(ctx)
	if err != nil || current.ID != id || current.ClaimToken == old.ClaimToken {
		t.Fatalf("expired claim not reassigned: %+v, %v", current, err)
	}
	if n, err := q.MarkOcrTaskDone(ctx, sqlcdb.MarkOcrTaskDoneParams{ID: id, Result: []byte(`{}`), ClaimToken: old.ClaimToken}); err != nil || n != 0 {
		t.Fatalf("stale worker completed task: n=%d err=%v", n, err)
	}
	if _, err := q.FailOrRequeueOcrTask(ctx, sqlcdb.FailOrRequeueOcrTaskParams{ID: id, ClaimToken: old.ClaimToken}); !errors.Is(err, pgx.ErrNoRows) {
		t.Fatalf("stale worker changed failure state: %v", err)
	}
	if n, err := q.MarkOcrTaskDone(ctx, sqlcdb.MarkOcrTaskDoneParams{ID: id, Result: []byte(`{}`), ClaimToken: current.ClaimToken}); err != nil || n != 1 {
		t.Fatalf("current worker could not finish: n=%d err=%v", n, err)
	}
}

type failProvider struct{}

func (failProvider) Name() string { return "fail" }
func (failProvider) Recognize(context.Context, string) (*provider.Result, error) {
	return nil, errors.New("recognize boom")
}

// circuitOpenProvider 模拟熔断器打开：返回 ErrCircuitOpen（worker 应延迟回队但不计重试）。
type circuitOpenProvider struct{}

func (circuitOpenProvider) Name() string { return "circuit-open" }
func (circuitOpenProvider) Recognize(context.Context, string) (*provider.Result, error) {
	return nil, provider.ErrCircuitOpen
}

// fakeTagger fake 知识点打标（worker.KpTagger）：err 非 nil 时模拟 llm-gateway 打标失败。
type fakeTagger struct {
	kpIDs []int64
	err   error
}

func (f fakeTagger) TagKp(context.Context, uuid.UUID, uuid.UUID, string) ([]int64, error) {
	return f.kpIDs, f.err
}

func TestOcrWorkerSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	// 队列是共享资源：清掉其他测试遗留的 PENDING 任务，保证认领到的就是本测试造的
	if _, err := pool.Exec(ctx, `DELETE FROM ocr_tasks`); err != nil {
		t.Fatalf("clean ocr_tasks: %v", err)
	}

	t.Run("成功闭环：DONE 且 mistake-svc 收到回写", func(t *testing.T) {
		uid, mistakeID, taskID := seedTask(t, pool)
		fake := &fakeMistakeServer{}
		w := worker.New(pool, provider.NewMockProvider(), newFakeWriter(t, fake), nil)

		w.Tick(ctx)

		var status string
		var result []byte
		var processedAt *bool
		if err := pool.QueryRow(ctx,
			`SELECT status, result, processed_at IS NOT NULL FROM ocr_tasks WHERE id = $1`, taskID).
			Scan(&status, &result, &processedAt); err != nil {
			t.Fatal(err)
		}
		if status != "DONE" {
			t.Fatalf("status = %s, want DONE", status)
		}
		if !*processedAt {
			t.Fatal("processed_at 未设置")
		}
		if len(result) == 0 {
			t.Fatal("result 为空")
		}

		if fake.callCount() != 1 {
			t.Fatalf("fake mistake-svc 调用次数 = %d, want 1", fake.callCount())
		}
		call := fake.calls[0]
		if call.MistakeId != mistakeID.String() {
			t.Fatalf("回写 mistake_id = %s, want %s", call.MistakeId, mistakeID)
		}
		if fake.userIDs[0] != uid.String() {
			t.Fatalf("x-user-id = %q, want %s", fake.userIDs[0], uid)
		}
		if call.Recognized == nil || call.Recognized.StemText == "" || call.Recognized.StemLatex == "" {
			t.Fatalf("recognized 内容为空: %+v", call.Recognized)
		}
		if len(call.SuggestedKpIds) == 0 {
			t.Fatal("suggested_kp_ids 为空")
		}

		// 队列已清空：再次 Tick 无任务可认领，不产生第二次回写
		w.Tick(ctx)
		if fake.callCount() != 1 {
			t.Fatalf("空队列不应有回写, calls = %d", fake.callCount())
		}

		// outbox 事件 mistake.recognized 已落库（与 MarkOcrTaskDone 同事务）
		var evPayload []byte
		var eventID string
		if err := pool.QueryRow(ctx,
			`SELECT event_id::text, payload FROM outbox_events
			 WHERE event_type = 'mistake.recognized' AND payload->>'mistake_id' = $1`,
			mistakeID.String()).Scan(&eventID, &evPayload); err != nil {
			t.Fatalf("outbox 缺少 mistake.recognized 事件: %v", err)
		}
		var parsed struct {
			Recognized struct {
				StemText  string   `json:"stem_text"`
				StemLatex string   `json:"stem_latex"`
				Images    []string `json:"images"`
			} `json:"recognized"`
			SuggestedKpIDs []int64 `json:"suggested_kp_ids"`
		}
		if err := json.Unmarshal(evPayload, &parsed); err != nil {
			t.Fatalf("事件 payload 解析: %v", err)
		}
		if parsed.Recognized.StemText == "" || parsed.Recognized.StemLatex == "" {
			t.Fatalf("事件 recognized 内容为空: %s", evPayload)
		}
		if eventID != call.ResultId || len(parsed.Recognized.Images) != 1 || parsed.Recognized.Images[0] != call.Recognized.Images[0] {
			t.Fatalf("RPC and event must share identity and complete content: %s", evPayload)
		}
		if len(parsed.SuggestedKpIDs) == 0 {
			t.Fatal("事件 suggested_kp_ids 为空")
		}
	})

	t.Run("识别失败：回队 PENDING，重试耗尽置 FAILED", func(t *testing.T) {
		_, _, taskID := seedTask(t, pool)
		fake := &fakeMistakeServer{}
		w := worker.New(pool, failProvider{}, newFakeWriter(t, fake), nil)

		w.Tick(ctx)
		var status string
		var retry int32
		var nextRetryAt *time.Time
		if err := pool.QueryRow(ctx, `SELECT status, retry_count, next_retry_at FROM ocr_tasks WHERE id = $1`, taskID).
			Scan(&status, &retry, &nextRetryAt); err != nil {
			t.Fatal(err)
		}
		if status != "PENDING" || retry != 1 {
			t.Fatalf("失败后应回队: status=%s retry_count=%d", status, retry)
		}
		// 退避（000018）：回队时设 next_retry_at ≈ 30s 后，期间不可认领
		if nextRetryAt == nil || time.Until(*nextRetryAt) < 20*time.Second || time.Until(*nextRetryAt) > 40*time.Second {
			t.Fatalf("回队应设 next_retry_at ≈ 30s 后, got %v", nextRetryAt)
		}
		if fake.callCount() != 0 {
			t.Fatal("识别失败不应回写 mistake-svc")
		}

		// 模拟已重试 3 次且退避已过：再失败 → FAILED 死信
		if _, err := pool.Exec(ctx, `UPDATE ocr_tasks SET retry_count = 3, next_retry_at = NULL WHERE id = $1`, taskID); err != nil {
			t.Fatal(err)
		}
		w.Tick(ctx)
		if err := pool.QueryRow(ctx, `SELECT status, retry_count FROM ocr_tasks WHERE id = $1`, taskID).
			Scan(&status, &retry); err != nil {
			t.Fatal(err)
		}
		if status != "FAILED" || retry != 4 {
			t.Fatalf("重试耗尽应 FAILED: status=%s retry_count=%d", status, retry)
		}
	})

	t.Run("熔断打开：延迟回队但不计重试", func(t *testing.T) {
		_, _, taskID := seedTask(t, pool)
		fake := &fakeMistakeServer{}
		w := worker.New(pool, circuitOpenProvider{}, newFakeWriter(t, fake), nil)

		w.Tick(ctx)
		var status string
		var retry int32
		var nextRetryAt *time.Time
		if err := pool.QueryRow(ctx, `SELECT status, retry_count, next_retry_at FROM ocr_tasks WHERE id = $1`, taskID).
			Scan(&status, &retry, &nextRetryAt); err != nil {
			t.Fatal(err)
		}
		if status != "PENDING" || retry != 0 {
			t.Fatalf("熔断冷却不应烧重试预算: status=%s retry_count=%d", status, retry)
		}
		if nextRetryAt == nil || time.Until(*nextRetryAt) < 20*time.Second {
			t.Fatalf("熔断回队应设 next_retry_at ≈ 30s 后, got %v", nextRetryAt)
		}
		if fake.callCount() != 0 {
			t.Fatal("熔断拒绝不应回写 mistake-svc")
		}
		// 冷却期内不可认领：再次 Tick 不会处理该任务
		w.Tick(ctx)
		if err := pool.QueryRow(ctx, `SELECT status FROM ocr_tasks WHERE id = $1`, taskID).Scan(&status); err != nil {
			t.Fatal(err)
		}
		if status != "PENDING" {
			t.Fatalf("冷却期内不应被认领, status=%s", status)
		}
		// 清理回队任务：队列共享，遗留 PENDING 会被后续子测试的 Tick 抢先认领
		if _, err := pool.Exec(ctx, `DELETE FROM ocr_tasks WHERE id = $1`, taskID); err != nil {
			t.Fatal(err)
		}
	})

	t.Run("回写失败同样回队", func(t *testing.T) {
		_, _, taskID := seedTask(t, pool)
		fake := &fakeMistakeServer{err: errors.New("mistake-svc down")}
		w := worker.New(pool, provider.NewMockProvider(), newFakeWriter(t, fake), nil)

		w.Tick(ctx)
		var status string
		if err := pool.QueryRow(ctx, `SELECT status FROM ocr_tasks WHERE id = $1`, taskID).Scan(&status); err != nil {
			t.Fatal(err)
		}
		if status != "PENDING" {
			t.Fatalf("回写失败应回队 PENDING, got %s", status)
		}
		// 清理回队任务：队列共享，遗留 PENDING 会被后续子测试的 Tick 抢先认领
		if _, err := pool.Exec(ctx, `DELETE FROM ocr_tasks WHERE id = $1`, taskID); err != nil {
			t.Fatal(err)
		}
	})

	t.Run("正常打标：suggested_kp_ids 来自 llm-gateway", func(t *testing.T) {
		_, mistakeID, taskID := seedTask(t, pool)
		fake := &fakeMistakeServer{}
		tagger := fakeTagger{kpIDs: []int64{7, 8}}
		w := worker.New(pool, provider.NewMockProvider(), newFakeWriter(t, fake), tagger)

		if status := tickUntil(t, w, pool, taskID); status != "DONE" {
			t.Fatalf("status = %s, want DONE", status)
		}

		call := fake.callFor(mistakeID.String())
		if call == nil {
			t.Fatalf("fake mistake-svc 未收到 mistake %s 的回写", mistakeID)
		}
		if len(call.SuggestedKpIds) != 2 || call.SuggestedKpIds[0] != 7 || call.SuggestedKpIds[1] != 8 {
			t.Fatalf("回写 suggested_kp_ids = %v, want [7 8]（打标结果覆盖 provider 值）", call.SuggestedKpIds)
		}

		// 事件 payload 同样带打标结果
		var evPayload []byte
		if err := pool.QueryRow(ctx,
			`SELECT payload FROM outbox_events
			 WHERE event_type = 'mistake.recognized' AND payload->>'mistake_id' = $1`,
			mistakeID.String()).Scan(&evPayload); err != nil {
			t.Fatalf("outbox 缺少 mistake.recognized 事件: %v", err)
		}
		var parsed struct {
			SuggestedKpIDs []int64 `json:"suggested_kp_ids"`
		}
		if err := json.Unmarshal(evPayload, &parsed); err != nil {
			t.Fatalf("事件 payload 解析: %v", err)
		}
		if len(parsed.SuggestedKpIDs) != 2 || parsed.SuggestedKpIDs[0] != 7 || parsed.SuggestedKpIDs[1] != 8 {
			t.Fatalf("事件 suggested_kp_ids = %v, want [7 8]", parsed.SuggestedKpIDs)
		}
	})

	t.Run("打标失败降级：空列表不阻断 OCR 主流程", func(t *testing.T) {
		_, mistakeID, taskID := seedTask(t, pool)
		fake := &fakeMistakeServer{}
		tagger := fakeTagger{err: errors.New("llm-gateway down")}
		w := worker.New(pool, provider.NewMockProvider(), newFakeWriter(t, fake), tagger)

		// 任务照常 DONE、回写照常发生
		if status := tickUntil(t, w, pool, taskID); status != "DONE" {
			t.Fatalf("打标失败不应阻断主流程: status = %s, want DONE", status)
		}
		call := fake.callFor(mistakeID.String())
		if call == nil {
			t.Fatalf("fake mistake-svc 未收到 mistake %s 的回写", mistakeID)
		}
		if len(call.SuggestedKpIds) != 0 {
			t.Fatalf("打标失败应降级为空列表, got %v", call.SuggestedKpIds)
		}
	})
}
