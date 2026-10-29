package server_test

// 单元测试：复习提醒入队的载荷格式与 member 选择（不依赖 Redis/PG，用记录型 fake 队列）。

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/services/review/internal/server"
)

// recordingQueue 记录型 pusherQueue fake。
type recordingQueue struct {
	member  string
	at      time.Time
	payload []byte
	calls   int
}

func (r *recordingQueue) Push(_ context.Context, member string, at time.Time, payload []byte) error {
	r.calls++
	r.member, r.at, r.payload = member, at, payload
	return nil
}

func TestRedisReminderPusherPayload(t *testing.T) {
	q := &recordingQueue{}
	p := server.NewRedisReminderPusher(q)

	planID, userID := uuid.New(), uuid.New()
	at := time.Now().Add(24 * time.Hour).Truncate(time.Second)
	if err := p.PushReminder(context.Background(), planID, userID, at); err != nil {
		t.Fatal(err)
	}

	// member = plan_id：同一计划改期重 Push 即覆盖（延迟队列重排语义）
	if q.member != planID.String() {
		t.Fatalf("member 应为 plan_id, got %q", q.member)
	}
	if !q.at.Equal(at) {
		t.Fatalf("触发时间应为 next_review_at, got %v", q.at)
	}
	var payload server.ReminderPayload
	if err := json.Unmarshal(q.payload, &payload); err != nil {
		t.Fatalf("载荷应为 JSON: %v", err)
	}
	if payload.PlanID != planID.String() || payload.UserID != userID.String() || !payload.NextReviewAt.Equal(at) {
		t.Fatalf("载荷内容错误: %+v", payload)
	}
}

func TestNoopReminderPusher(t *testing.T) {
	if err := (server.NoopReminderPusher{}).PushReminder(context.Background(), uuid.New(), uuid.New(), time.Now()); err != nil {
		t.Fatal(err)
	}
}
