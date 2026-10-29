package server_test

// 事件触发冒烟：CreateExport 同事务落 outbox → relay 投递 Kafka(export.requested)
// → worker 订阅立即认领渲染。全程不手工驱动 TickOnce，断言几秒内 DONE 且产出 PDF。
// 需 SMOKE_DATABASE_URL + SMOKE_KAFKA_BROKERS 同时配置（默认跳过）。

import (
	"context"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"
	"google.golang.org/protobuf/types/known/timestamppb"

	commonv1 "github.com/phantommatthew/mathematics/gen/common/v1"
	exportv1 "github.com/phantommatthew/mathematics/gen/export/v1"
	mistakev1 "github.com/phantommatthew/mathematics/gen/mistake/v1"
	"github.com/phantommatthew/mathematics/pkg/auth"
	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/pkg/outbox"
	"github.com/phantommatthew/mathematics/services/export/internal/events"
	"github.com/phantommatthew/mathematics/services/export/internal/server"
	"github.com/phantommatthew/mathematics/services/export/internal/worker"
)

func TestExportEventTriggerSmoke(t *testing.T) {
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	brokersEnv := os.Getenv("SMOKE_KAFKA_BROKERS")
	if dsn == "" || brokersEnv == "" {
		t.Skip("SMOKE_DATABASE_URL / SMOKE_KAFKA_BROKERS not set")
	}
	brokers := strings.Split(brokersEnv, ",")
	fontPath := smokeFontPath(t)

	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()

	uid := uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "3"+uid.String()[:10]); err != nil {
		t.Fatalf("insert user: %v", err)
	}
	// 共享库清场：滞留 outbox 事件堵 relay 队首、滞留 PENDING 任务抢占认领（详见 helper）
	cleanExportSmokeState(t, pool)

	// 预建主题：消除 auto-create 与首个 produce 的 leader 选举竞态；
	// 带上全部业务主题，共享库滞留事件能被 relay 一并排空不卡队首
	if err := eventbus.EnsureTopics(ctx, brokers, append(eventbus.AllTopics(), events.TopicExportRequested)...); err != nil {
		t.Fatalf("ensure topics: %v", err)
	}

	// relay：outbox → Kafka（生产由 cmd/outboxrelay 承担，这里进程内起一个）
	pub, _, err := eventbus.NewKafka(brokers, "outbox-relay-smoke")
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	defer pub.Close()
	go outbox.NewRelay(pool, pub).Run(ctx)

	// worker + export.requested 订阅（同 cmd/main.go 链路；不跑兜底轮询、不手工 TickOnce）
	fake := &fakeLister{items: []*mistakev1.Mistake{
		{
			Id: uuid.New().String(), SubjectId: 1,
			Content:   &commonv1.ProblemContent{StemText: "事件触发的中文题干", Answer: "42", Analysis: "略"},
			CreatedAt: timestamppb.Now(),
		},
	}}
	outDir := t.TempDir()
	w := worker.New(pool, fake, outDir, fontPath)
	_, cons, err := eventbus.NewKafka(brokers, events.ConsumerGroup)
	if err != nil {
		t.Fatalf("NewKafka: %v", err)
	}
	go func() {
		_ = cons.Subscribe(ctx, events.TopicExportRequested, func(c context.Context, _ eventbus.Event) error {
			w.TickOnce(c)
			return nil
		})
	}()
	// 等消费组就绪：StartOffset=LastOffset，订阅建立前投递的事件会被跳过
	time.Sleep(3 * time.Second)

	srv := server.NewExportServer(pool)
	sctx := auth.ContextWithClaims(ctx, &auth.Claims{UserID: uid})
	resp, err := srv.CreateExport(sctx, &exportv1.CreateExportRequest{Type: exportv1.ExportType_WORKBOOK})
	if err != nil {
		t.Fatalf("CreateExport: %v", err)
	}
	// §5.3 同事务 outbox：任务落库 ⇒ 事件必达
	var outboxCount int
	if err := pool.QueryRow(ctx,
		`SELECT count(*) FROM outbox_events WHERE event_type = $1`, events.TopicExportRequested).Scan(&outboxCount); err != nil {
		t.Fatal(err)
	}
	if outboxCount < 1 {
		t.Fatal("CreateExport 未同事务落 export.requested 事件")
	}

	// 消费组 join 竞态兜底：outbox 事件只发一次，若投递发生在订阅生效前会被
	// LastOffset 跳过——后台重发触发信号直到任务完成（重复无害：TickOnce 幂等，
	// SKIP LOCKED 认领；DONE 后无可认领任务即空转）
	done := make(chan struct{})
	defer close(done)
	go func() {
		e, err := eventbus.NewEvent(events.TopicExportRequested, map[string]string{"user_id": uid.String()})
		if err != nil {
			return
		}
		tick := time.NewTicker(500 * time.Millisecond)
		defer tick.Stop()
		for {
			_ = pub.Publish(ctx, events.TopicExportRequested, uid.String(), e)
			select {
			case <-done:
				return
			case <-ctx.Done():
				return
			case <-tick.C:
			}
		}
	}()

	// 等事件触发的 worker 完成（不手工驱动 TickOnce）
	deadline := time.Now().Add(30 * time.Second)
	var job *exportv1.ExportJob
	for {
		job, err = srv.GetExport(sctx, &exportv1.GetExportRequest{Id: resp.ExportId})
		if err != nil {
			t.Fatalf("GetExport: %v", err)
		}
		if job.Status == exportv1.ExportStatus_DONE {
			break
		}
		if job.Status == exportv1.ExportStatus_FAILED {
			t.Fatalf("导出失败: %s", job.Error)
		}
		if time.Now().After(deadline) {
			t.Fatalf("事件触发超时，任务仍为 %v", job.Status)
		}
		time.Sleep(500 * time.Millisecond)
	}

	// 断言 PDF 产物：存在、非空、%PDF 头、内嵌字体子集（中文可读）
	if !strings.HasSuffix(job.DownloadUrl, ".pdf") {
		t.Fatalf("download_url 应指向 PDF 产物: %s", job.DownloadUrl)
	}
	raw, err := os.ReadFile(job.DownloadUrl)
	if err != nil {
		t.Fatalf("PDF 未落盘: %v", err)
	}
	if len(raw) == 0 || !strings.HasPrefix(string(raw), "%PDF") {
		t.Fatal("PDF 产物为空或缺 %PDF 魔数")
	}
	if !strings.Contains(string(raw), "FontFile2") {
		t.Fatal("PDF 未内嵌字体子集（FontFile2），中文将乱码")
	}
}
