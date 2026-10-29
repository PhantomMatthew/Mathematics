package consumer_test

// 单元测试：复习提醒 worker Tick 逻辑（不依赖 Redis/PG）——
// fake popper 喂消息、注入 deliverer 记录调用。

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/phantommatthew/mathematics/pkg/delayqueue"
	"github.com/phantommatthew/mathematics/services/notification/internal/consumer"
)

// fakePopper 喂固定消息的 duePopper fake。
type fakePopper struct {
	msgs []delayqueue.Message
	err  error
}

func (f *fakePopper) PopDue(context.Context, time.Time, int) ([]delayqueue.Message, error) {
	return f.msgs, f.err
}

// deliverRecord 一次投递调用的记录。
type deliverRecord struct {
	uid         uuid.UUID
	title, body string
	data        map[string]string
}

// newWorkerWithRecorder 构造注入记录型 deliverer 的 worker（pool=nil，不会触达）。
func newWorkerWithRecorder(popper *fakePopper) (*consumer.ReminderWorker, *[]deliverRecord) {
	records := &[]deliverRecord{}
	w := consumer.NewReminderWorker(nil, nil, popper,
		consumer.WithReminderDeliverer(
			func(_ context.Context, uid uuid.UUID, title, body string, data map[string]string) (int32, int32, error) {
				*records = append(*records, deliverRecord{uid: uid, title: title, body: body, data: data})
				return 1, 0, nil
			}))
	return w, records
}

func mustPayload(t *testing.T, p any) []byte {
	t.Helper()
	raw, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

func TestReminderWorkerTick(t *testing.T) {
	uid, planID := uuid.New(), uuid.New()
	popper := &fakePopper{msgs: []delayqueue.Message{
		{Member: planID.String(), Payload: mustPayload(t, map[string]string{
			"plan_id": planID.String(), "user_id": uid.String(),
		})},
	}}
	w, records := newWorkerWithRecorder(popper)

	if err := w.Tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(*records) != 1 {
		t.Fatalf("应投递 1 次, got %d", len(*records))
	}
	got := (*records)[0]
	if got.uid != uid {
		t.Fatalf("uid 错误: %v", got.uid)
	}
	if got.title != "复习提醒" || got.body != "你有错题到复习时间了" {
		t.Fatalf("文案错误: title=%q body=%q", got.title, got.body)
	}
	if got.data["route"] != "/review/today" || got.data["plan_id"] != planID.String() {
		t.Fatalf("跳转载荷错误: %v", got.data)
	}
}

func TestReminderWorkerTickSkipsBadMessages(t *testing.T) {
	popper := &fakePopper{msgs: []delayqueue.Message{
		{Member: "bad-json", Payload: []byte("{not json")},
		{Member: "bad-uid", Payload: mustPayload(t, map[string]string{"plan_id": uuid.NewString(), "user_id": "xx"})},
	}}
	w, records := newWorkerWithRecorder(popper)

	if err := w.Tick(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(*records) != 0 {
		t.Fatalf("坏消息应被丢弃不投递, got %d", len(*records))
	}
}

func TestReminderWorkerTickPopError(t *testing.T) {
	popper := &fakePopper{err: errors.New("redis down")}
	w, _ := newWorkerWithRecorder(popper)
	if err := w.Tick(context.Background()); err == nil {
		t.Fatal("PopDue 失败应返回错误")
	}
}

func TestReminderWorkerTickDeliverFailureNotRetried(t *testing.T) {
	uid := uuid.New()
	popper := &fakePopper{msgs: []delayqueue.Message{
		{Member: "m1", Payload: mustPayload(t, map[string]string{"plan_id": uuid.NewString(), "user_id": uid.String()})},
	}}
	// 投递失败：Tick 不返回错误（已认领不重投，仅记日志）
	w := consumer.NewReminderWorker(nil, nil, popper,
		consumer.WithReminderDeliverer(
			func(context.Context, uuid.UUID, string, string, map[string]string) (int32, int32, error) {
				return 0, 0, fmt.Errorf("db down")
			}))
	if err := w.Tick(context.Background()); err != nil {
		t.Fatalf("投递失败不应使 Tick 返回错误（不重投）: %v", err)
	}
}
