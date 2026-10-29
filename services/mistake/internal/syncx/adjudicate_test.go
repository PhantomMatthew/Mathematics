package syncx

import (
	"testing"
	"time"
)

var base = time.Date(2026, 10, 9, 8, 0, 0, 0, time.UTC)

func TestAdjudicate(t *testing.T) {
	cases := []struct {
		name                       string
		serverExists, serverDelete bool
		serverUpdatedAt            time.Time
		clientUpdatedAt            time.Time
		serverNow                  time.Time
		op                         string
		want                       Verdict
	}{
		{
			name:            "新建：服务端无记录",
			clientUpdatedAt: base, serverNow: base, op: "create",
			want: VerdictApply,
		},
		{
			name:            "删除服务端没有的实体：空操作",
			clientUpdatedAt: base, serverNow: base, op: "delete",
			want: VerdictNoop,
		},
		{
			name:         "LWW：客户端更新",
			serverExists: true, serverUpdatedAt: base,
			clientUpdatedAt: base.Add(time.Minute), serverNow: base.Add(2 * time.Minute),
			op: "update", want: VerdictApply,
		},
		{
			name:         "LWW：服务端更新 → 冲突",
			serverExists: true, serverUpdatedAt: base.Add(time.Minute),
			clientUpdatedAt: base, serverNow: base.Add(2 * time.Minute),
			op: "update", want: VerdictConflict,
		},
		{
			name:         "LWW 平局取服务端",
			serverExists: true, serverUpdatedAt: base,
			clientUpdatedAt: base, serverNow: base,
			op: "update", want: VerdictConflict,
		},
		{
			name:         "时钟异常（快 6 分钟）→ 服务端胜出",
			serverExists: true, serverUpdatedAt: base.Add(-time.Hour),
			clientUpdatedAt: base.Add(6 * time.Minute), serverNow: base,
			op: "update", want: VerdictConflict,
		},
		{
			name:         "离线六分钟的更新不视为时钟异常",
			serverExists: true, serverUpdatedAt: base.Add(-2 * time.Hour),
			clientUpdatedAt: base.Add(-6 * time.Minute), serverNow: base,
			op: "update", want: VerdictApply,
		},
		{
			name:         "tombstone 复活：客户端时间更新",
			serverExists: true, serverDelete: true, serverUpdatedAt: base,
			clientUpdatedAt: base.Add(time.Minute), serverNow: base.Add(2 * time.Minute),
			op: "create", want: VerdictApply,
		},
		{
			name:         "tombstone 维持：服务端删除更新",
			serverExists: true, serverDelete: true, serverUpdatedAt: base.Add(time.Minute),
			clientUpdatedAt: base, serverNow: base.Add(2 * time.Minute),
			op: "update", want: VerdictNoop,
		},
	}

	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := Adjudicate(c.serverExists, c.serverDelete, c.serverUpdatedAt, c.clientUpdatedAt, c.serverNow, c.op)
			if got != c.want {
				t.Errorf("Adjudicate = %v, want %v", got, c.want)
			}
		})
	}
}

func TestOfflineMutations(t *testing.T) {
	for _, op := range []string{"create", "update", "delete"} {
		t.Run(op, func(t *testing.T) {
			got := Adjudicate(op != "create", false, base.Add(-2*time.Hour), base.Add(-time.Hour), base, op)
			if got != VerdictApply {
				t.Fatalf("offline %s: got %v", op, got)
			}
		})
	}
	if got := Adjudicate(true, false, base, base.Add(-time.Hour), base, "update", 10, 10); got != VerdictApply {
		t.Fatalf("unchanged base must accept delayed edit: %v", got)
	}
}
