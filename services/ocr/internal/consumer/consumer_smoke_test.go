package consumer_test

// 冒烟测试：mistake.created 消费幂等（SMOKE_DATABASE_URL 启用，默认跳过）。
// 验证：同一 event_id 调两次只插一条 ocr_task / 一条 processed_events；
// image_url 为空时不建任务但仍落幂等记录（不重投）。

import (
	"context"
	"os"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/phantommatthew/mathematics/pkg/eventbus"
	"github.com/phantommatthew/mathematics/services/ocr/internal/consumer"
)

func smokeDSN(t *testing.T) string {
	t.Helper()
	dsn := os.Getenv("SMOKE_DATABASE_URL")
	if dsn == "" {
		t.Skip("SMOKE_DATABASE_URL not set")
	}
	return dsn
}

// seedMistake 造 user + subject + mistake，返回属主与 mistake ID（ocr_tasks.mistake_id 有外键）。
func seedMistake(t *testing.T, pool *pgxpool.Pool) (uid, mistakeID uuid.UUID) {
	t.Helper()
	ctx := context.Background()
	uid = uuid.New()
	if _, err := pool.Exec(ctx, `INSERT INTO users (id, phone) VALUES ($1, $2)`, uid, "4"+uid.String()[:10]); err != nil {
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
	return uid, mistakeID
}

func TestMistakeCreatedConsumerSmoke(t *testing.T) {
	dsn := smokeDSN(t)
	ctx := context.Background()
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("connect: %v", err)
	}
	defer pool.Close()
	c := consumer.New(pool)

	t.Run("幂等：同一 event_id 调两次只插一条 ocr_task", func(t *testing.T) {
		uid, mistakeID := seedMistake(t, pool)
		// 共享队列：子测试结束清理任务，避免被并行跑的 worker 冒烟测试认领
		t.Cleanup(func() {
			if _, err := pool.Exec(context.Background(),
				`DELETE FROM ocr_tasks WHERE mistake_id = $1`, mistakeID); err != nil {
				t.Logf("清理 ocr_tasks: %v", err)
			}
		})
		ev, err := eventbus.NewEvent(eventbus.TopicMistakeCreated, consumer.MistakeCreatedPayload{
			MistakeID: mistakeID.String(),
			UserID:    uid.String(),
			ImageURL:  "https://oss.example.com/img/" + mistakeID.String() + ".jpg",
			SubjectID: 1,
		})
		if err != nil {
			t.Fatal(err)
		}

		if err := c.HandleMistakeCreated(ctx, ev); err != nil {
			t.Fatalf("首次消费: %v", err)
		}
		if err := c.HandleMistakeCreated(ctx, ev); err != nil {
			t.Fatalf("重复消费应返回成功: %v", err)
		}

		var taskCount int
		var status, imageURL string
		var taskUserID uuid.UUID
		rows, err := pool.Query(ctx,
			`SELECT status, image_url, user_id FROM ocr_tasks WHERE mistake_id = $1`, mistakeID)
		if err != nil {
			t.Fatal(err)
		}
		for rows.Next() {
			taskCount++
			if err := rows.Scan(&status, &imageURL, &taskUserID); err != nil {
				t.Fatal(err)
			}
		}
		rows.Close()
		if taskCount != 1 {
			t.Fatalf("ocr_tasks 行数 = %d, want 1", taskCount)
		}
		if status != "PENDING" {
			t.Fatalf("status = %s, want PENDING", status)
		}
		if imageURL == "" {
			t.Fatal("image_url 为空")
		}
		if taskUserID != uid {
			t.Fatalf("ocr_tasks.user_id = %s, want %s（事件 payload 写入冗余列）", taskUserID, uid)
		}

		var processed int
		if err := pool.QueryRow(ctx,
			`SELECT count(*) FROM processed_events WHERE event_id = $1 AND consumer = 'ocr-svc'`, ev.ID).
			Scan(&processed); err != nil {
			t.Fatal(err)
		}
		if processed != 1 {
			t.Fatalf("processed_events 行数 = %d, want 1", processed)
		}
	})

	t.Run("image_url 为空：不建任务但落幂等记录", func(t *testing.T) {
		_, mistakeID := seedMistake(t, pool)
		ev, err := eventbus.NewEvent(eventbus.TopicMistakeCreated, consumer.MistakeCreatedPayload{
			MistakeID: mistakeID.String(),
			SubjectID: 1,
		})
		if err != nil {
			t.Fatal(err)
		}
		if err := c.HandleMistakeCreated(ctx, ev); err != nil {
			t.Fatalf("消费: %v", err)
		}
		var taskCount int
		if err := pool.QueryRow(ctx,
			`SELECT count(*) FROM ocr_tasks WHERE mistake_id = $1`, mistakeID).Scan(&taskCount); err != nil {
			t.Fatal(err)
		}
		if taskCount != 0 {
			t.Fatalf("无图不应建任务, got %d", taskCount)
		}
		var processed int
		if err := pool.QueryRow(ctx,
			`SELECT count(*) FROM processed_events WHERE event_id = $1 AND consumer = 'ocr-svc'`, ev.ID).
			Scan(&processed); err != nil {
			t.Fatal(err)
		}
		if processed != 1 {
			t.Fatalf("processed_events 行数 = %d, want 1（空图也应幂等记录）", processed)
		}
	})

	t.Run("坏消息：载荷无法解析时返回成功不重投", func(t *testing.T) {
		ev := eventbus.Event{ID: uuid.NewString(), Type: eventbus.TopicMistakeCreated, Payload: []byte(`{"mistake_id":`)} // 截断的 JSON
		if err := c.HandleMistakeCreated(ctx, ev); err != nil {
			t.Fatalf("坏消息应返回成功（避免无限重投）: %v", err)
		}
	})

	t.Run("旧版事件缺 user_id：只读回填 mistakes 属主", func(t *testing.T) {
		uid, mistakeID := seedMistake(t, pool)
		t.Cleanup(func() {
			if _, err := pool.Exec(context.Background(),
				`DELETE FROM ocr_tasks WHERE mistake_id = $1`, mistakeID); err != nil {
				t.Logf("清理 ocr_tasks: %v", err)
			}
		})
		ev, err := eventbus.NewEvent(eventbus.TopicMistakeCreated, consumer.MistakeCreatedPayload{
			MistakeID: mistakeID.String(),
			ImageURL:  "https://oss.example.com/img/" + mistakeID.String() + ".jpg",
			SubjectID: 1,
		})
		if err != nil {
			t.Fatal(err)
		}
		if err := c.HandleMistakeCreated(ctx, ev); err != nil {
			t.Fatalf("消费: %v", err)
		}
		var taskUserID uuid.UUID
		if err := pool.QueryRow(ctx,
			`SELECT user_id FROM ocr_tasks WHERE mistake_id = $1`, mistakeID).Scan(&taskUserID); err != nil {
			t.Fatal(err)
		}
		if taskUserID != uid {
			t.Fatalf("回填 ocr_tasks.user_id = %s, want %s", taskUserID, uid)
		}
	})
}
